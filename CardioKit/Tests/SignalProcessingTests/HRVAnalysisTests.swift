import CardioCore
import XCTest
@testable import SignalProcessing

final class HRVAnalysisTests: XCTestCase {

    /// Beat times from intervals (seconds), starting at t0.
    private func beats(_ rrMs: [Double], t0: Double = 100) -> (times: [Double], rrMs: [Double]) {
        var t = t0
        var times = [Double]()
        for rr in rrMs {
            t += rr / 1000
            times.append(t)
        }
        return (times, rrMs)
    }

    // MARK: - Artefact / ectopic classification

    func testPrematureBeatWithCompensatoryPauseIsFlaggedAsAPair() {
        let rr = Array(repeating: 800.0, count: 10) + [480, 1120] + Array(repeating: 800.0, count: 10)
        let c = RRClassifier.classify(rr)
        XCTAssertEqual(c[10], .prematureCandidate)
        XCTAssertEqual(c[11], .compensatoryPause)
        XCTAssertEqual(c.filter { $0 == .normal }.count, 20)
    }

    func testIsolatedOutliersAreArtefactsAndImplausibleValuesOutOfRange() {
        let rr = Array(repeating: 800.0, count: 10) + [1600] + Array(repeating: 800.0, count: 5) + [120, 800, 4000]
        let c = RRClassifier.classify(rr)
        XCTAssertEqual(c[10], .artefact)          // missed beat: twice the local median
        XCTAssertEqual(c[16], .outOfRange)
        XCTAssertEqual(c[18], .outOfRange)
    }

    func testRespiratoryModulationIsNotFlagged() {
        // ±15 % sinus arrhythmia changes gradually from beat to beat: it is rhythm, not artefact.
        let rr = (0..<60).map { 700 + 105 * sin(Double($0) * 2 * .pi / 5) }
        XCTAssertTrue(RRClassifier.classify(rr).allSatisfy { $0 == .normal })
    }

    // MARK: - Time domain and Poincaré

    func testTimeDomainMetricsOnAKnownSeries() throws {
        // 900, 1000, 1100, 1000, … : mean 1000, successive differences all ±100.
        let pattern: [Double] = [900, 1000, 1100, 1000]
        let (t, rr) = beats((0..<40).map { pattern[$0 % 4] })
        let m = try XCTUnwrap(HRVAnalysis.analyze(beatTimes: t, rrMs: rr, profile: .human))
        XCTAssertEqual(m.acceptedCount, 40)
        XCTAssertEqual(m.meanRRMs, 1000, accuracy: 1e-9)
        XCTAssertEqual(m.meanHeartRateBPM, 60, accuracy: 1e-9)
        XCTAssertEqual(m.rmssdMs, 100, accuracy: 1e-9)
        XCTAssertEqual(m.pnn50, 1, accuracy: 1e-9)
        XCTAssertEqual(m.sdnnMs, (200_000.0 / 39).squareRoot(), accuracy: 1e-9)
        XCTAssertEqual(m.sd1Ms, m.rmssdMs / 2.0.squareRoot(), accuracy: 3)
        XCTAssertEqual(m.minHeartRateBPM, 60000 / 1100, accuracy: 1e-9)
        XCTAssertEqual(m.maxHeartRateBPM, 60000 / 900, accuracy: 1e-9)
    }

    func testFlaggedIntervalsAreExcludedFromVariability() throws {
        let rr = Array(repeating: 800.0, count: 20) + [480, 1120] + Array(repeating: 800.0, count: 20)
        let (t, _) = beats(rr)
        let m = try XCTUnwrap(HRVAnalysis.analyze(beatTimes: t, rrMs: rr, profile: .dog))
        XCTAssertEqual(m.rmssdMs, 0, accuracy: 1e-9)
        XCTAssertEqual(m.prematureCandidates, 1)
        XCTAssertEqual(m.intervalCount, 42)
        XCTAssertEqual(m.acceptedCount, 40)
    }

    func testVasovagalTonusIndexUsesTheLast20AcceptedIntervals() throws {
        // Older intervals are wildly variable; the last 20 alternate 700/900 ms.
        let older: [Double] = (0..<20).map { 600 + Double($0 % 5) * 100 }
        let recent: [Double] = (0..<20).map { $0 % 2 == 0 ? 700 : 900 }
        let rr = older + recent
        let (t, _) = beats(rr)
        let m = try XCTUnwrap(HRVAnalysis.analyze(beatTimes: t, rrMs: rr, profile: .dog))
        let variance = 100.0 * 100 * 20 / 19   // sample variance of the last 20, ms²
        XCTAssertEqual(try XCTUnwrap(m.vasovagalTonusIndex), log(variance), accuracy: 1e-9)
    }

    func testTooFewIntervalsGiveNoAnalysis() {
        let (t, rr) = beats([800, 800, 800])
        XCTAssertNil(HRVAnalysis.analyze(beatTimes: t, rrMs: rr, profile: .dog))
    }

    func testSuccessiveDifferencesDoNotCrossSegmentBreaks() throws {
        let rr = Array(repeating: 800.0, count: 20) + Array(repeating: 880.0, count: 20)
        let (t, _) = beats(rr)
        let segments = Array(repeating: 0, count: 20) + Array(repeating: 1, count: 20)
        let split = try XCTUnwrap(HRVAnalysis.analyze(beatTimes: t, rrMs: rr, segments: segments, profile: .dog))
        XCTAssertEqual(split.rmssdMs, 0, accuracy: 1e-9)
        let joined = try XCTUnwrap(HRVAnalysis.analyze(beatTimes: t, rrMs: rr, profile: .dog))
        XCTAssertEqual(joined.rmssdMs, (80.0 * 80 / 39).squareRoot(), accuracy: 1e-9)
    }

    func testLiveAnalysisUsesOnlyBeatsInsideTheWindow() throws {
        // Notifications every second, one 1 s interval each, from t = 0 to 600 s; the last
        // 60 s run at 750 ms instead.
        var packets = [StrapHeartRatePacket]()
        for k in 1...540 {
            packets.append(StrapHeartRatePacket(receivedAt: Double(k), bpm: 60, sensorContact: .detected, rrIntervalsS: [1.0]))
        }
        var t = 540.0
        while t < 600 {
            t += 0.75
            packets.append(StrapHeartRatePacket(receivedAt: t, bpm: 80, sensorContact: .detected, rrIntervalsS: [0.75]))
        }
        let live = try XCTUnwrap(HRVAnalysis.analyze(packets: packets, windowS: 60, now: t, profile: .dog))
        XCTAssertEqual(live.metrics.meanHeartRateBPM, 80, accuracy: 0.5)
        XCTAssertEqual(live.beats.count, live.metrics.intervalCount)
        XCTAssertTrue(live.beats.allSatisfy { $0.timeS >= t - 60 - 1e-9 })
        let longer = try XCTUnwrap(HRVAnalysis.analyze(packets: packets, windowS: 300, now: t, profile: .dog))
        XCTAssertLessThan(longer.metrics.meanHeartRateBPM, 70)
    }

    // MARK: - Spectrum and respiration

    func testRespiratoryRateIsFoundFromSinusArrhythmia() throws {
        // 100/min with ±50 ms modulation at 15 breaths/min, for 2 minutes.
        var rr = [Double](), t = [Double](), now = 0.0
        while now < 120 {
            let v = 600 + 50 * sin(2 * .pi * 0.25 * now)
            now += v / 1000
            rr.append(v)
            t.append(now)
        }
        let m = try XCTUnwrap(HRVAnalysis.analyze(beatTimes: t, rrMs: rr, profile: .dog))
        let breaths = try XCTUnwrap(m.respiratoryRatePerMin)
        XCTAssertEqual(breaths, 15, accuracy: 0.6)
        XCTAssertGreaterThan(try XCTUnwrap(m.hfPowerNU), 80)
    }

    func testNoClearRespiratoryPeakInAFlatRhythm() throws {
        var lcg: UInt64 = 42
        let rr = (0..<200).map { _ -> Double in
            lcg = lcg &* 6364136223846793005 &+ 1442695040888963407
            return 600 + Double(lcg >> 54) / 1024 * 4 - 2   // ±2 ms white jitter
        }
        let (t, _) = beats(rr)
        let m = try XCTUnwrap(HRVAnalysis.analyze(beatTimes: t, rrMs: rr, profile: .dog))
        XCTAssertNil(m.respiratoryRatePerMin)
    }

    func testHeartRateTrendIsReportedPerMinute() throws {
        // Heart rate falls steadily from 120 to 90 /min over about 2 minutes.
        var rr = [Double](), t = [Double](), now = 0.0
        while now < 120 {
            let bpm = 120 - 30 * now / 120
            let v = 60000 / bpm
            now += v / 1000
            rr.append(v)
            t.append(now)
        }
        let m = try XCTUnwrap(HRVAnalysis.analyze(beatTimes: t, rrMs: rr, profile: .dog))
        XCTAssertEqual(try XCTUnwrap(m.heartRateTrendBPMPerMin), -15, accuracy: 1)
    }
}
