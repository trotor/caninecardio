import XCTest
@testable import CardioCore

final class StrapTimingTests: XCTestCase {

    // MARK: - ECG sample times on the strap clock

    private func ecgFrame(_ ts: UInt64, n: Int, at receivedAt: Double = 0) -> StrapECGFrame {
        StrapECGFrame(sensorTimeNs: ts, receivedAt: receivedAt, samplesMicroV: Array(repeating: 0, count: n))
    }

    func testFirstFrameUsesNominalSpacingEndingAtItsTimestamp() {
        let t = ECGTiming.sampleSensorTimesNs(frames: [ecgFrame(1_000_000_000, n: 3)], nominalRateHz: 100)
        XCTAssertEqual(t, [980_000_000, 990_000_000, 1_000_000_000])
    }

    func testLaterFramesSpreadSamplesEvenlySinceThePreviousFrame() {
        // 3 samples over 33 ms since the previous frame: 11 ms apart, not the nominal 10 ms.
        let t = ECGTiming.sampleSensorTimesNs(frames: [ecgFrame(1_000_000_000, n: 1), ecgFrame(1_033_000_000, n: 3)],
                                              nominalRateHz: 100)
        XCTAssertEqual(t, [1_000_000_000, 1_011_000_000, 1_022_000_000, 1_033_000_000])
    }

    func testNonIncreasingTimestampFallsBackToNominalSpacing() {
        let t = ECGTiming.sampleSensorTimesNs(frames: [ecgFrame(1_000_000_000, n: 1), ecgFrame(1_000_000_000, n: 2)],
                                              nominalRateHz: 100)
        XCTAssertEqual(t, [1_000_000_000, 990_000_000, 1_000_000_000])
    }

    func testFrameAfterAGapIsNotStretchedAcrossIt() {
        // 5 s without frames (dropout or reconnect): the next frame's 3 samples are its last
        // 30 ms, not spread over the 5 s.
        let frames = [ecgFrame(1_000_000_000, n: 1), ecgFrame(6_000_000_000, n: 3)]
        let t = ECGTiming.sampleSensorTimesNs(frames: frames, nominalRateHz: 100)
        XCTAssertEqual(t, [1_000_000_000, 5_980_000_000, 5_990_000_000, 6_000_000_000])
        XCTAssertEqual(ECGTiming.gapCount(frames: frames, nominalRateHz: 100), 1)
    }

    func testOrdinaryClockDeviationIsNotAGap() {
        let frames = [ecgFrame(1_000_000_000, n: 1), ecgFrame(1_033_000_000, n: 3)]
        XCTAssertEqual(ECGTiming.gapCount(frames: frames, nominalRateHz: 100), 0)
    }

    /// Timestamps come from a Bluetooth device: extreme values must not trap (crash on save).
    func testExtremeTimestampsDoNotOverflow() {
        let frames = [ecgFrame(0x8000_0000_0000_0000, n: 3),   // Int64.min as a bit pattern
                      ecgFrame(0x7FFF_FFFF_FFFF_FFFF, n: 3),   // Int64.max
                      ecgFrame(0, n: 2)]
        XCTAssertEqual(ECGTiming.sampleSensorTimesNs(frames: frames, nominalRateHz: 130).count, 8)
        XCTAssertEqual(ECGTiming.gapCount(frames: frames, nominalRateHz: 130), 1)
        XCTAssertNotNil(StrapClockMapping.fit(sensorNs: frames.map(\.sensorTimeNs), receivedAt: [1, 2, 3]))
    }

    // MARK: - Strap clock → uptime mapping

    /// Frames every 0.5 s for 60 s; the strap clock runs 100 ppm slow relative to uptime;
    /// delivery latency is 15 ms plus up to 40 ms of jitter.
    func testLinearFitRecoversOffsetAndDrift() throws {
        let ref: UInt64 = 800_000_000_000_000_000
        var ns = [UInt64](), recv = [Double]()
        var rng = LCG(seed: 7)
        for k in 0..<120 {
            let sensorS = Double(k) * 0.5
            ns.append(ref + UInt64((sensorS * 1e9).rounded()))
            let uptime = 5000 + 1.0001 * sensorS
            recv.append(uptime + 0.015 + 0.04 * rng.unit())
        }
        let m = try XCTUnwrap(StrapClockMapping.fit(sensorNs: ns, receivedAt: recv))
        XCTAssertEqual(m.method, .linearLowerEnvelope)
        XCTAssertEqual(m.driftPPM, 100, accuracy: 30)
        // The lower envelope absorbs the minimum latency (15 ms): that part is not observable.
        XCTAssertEqual(m.uptime(forSensorNs: ref + 30_000_000_000), 5000 + 1.0001 * 30 + 0.015, accuracy: 0.004)
        XCTAssertEqual(m.medianDeliveryLatencyS, 0.02, accuracy: 0.01)
        XCTAssertEqual(m.frameCount, 120)
    }

    func testShortRecordingsUseOffsetOnly() throws {
        let m = try XCTUnwrap(StrapClockMapping.fit(sensorNs: [1_000_000_000, 1_500_000_000, 2_000_000_000],
                                                    receivedAt: [10.03, 10.52, 11.05]))
        XCTAssertEqual(m.method, .offsetOnly)
        XCTAssertEqual(m.slope, 1)
        XCTAssertEqual(m.uptime(forSensorNs: 1_500_000_000), 10.52, accuracy: 1e-9)
    }

    func testImplausibleDriftFallsBackToOffsetOnly() throws {
        // 1 % "drift" over 30 s is not a clock; it is a stall in delivery.
        let ns = (0..<61).map { UInt64($0) * 500_000_000 }
        let recv = (0..<61).map { 100 + Double($0) * 0.5 * 1.01 }
        let m = try XCTUnwrap(StrapClockMapping.fit(sensorNs: ns, receivedAt: recv))
        XCTAssertEqual(m.method, .offsetOnly)
    }

    func testNoFramesGiveNoMapping() {
        XCTAssertNil(StrapClockMapping.fit(sensorNs: [], receivedAt: []))
    }

    func testMappingHandlesTimesBeforeTheReference() throws {
        let m = try XCTUnwrap(StrapClockMapping.fit(sensorNs: [2_000_000_000], receivedAt: [50]))
        XCTAssertEqual(m.uptime(forSensorNs: 1_000_000_000), 49, accuracy: 1e-9)
    }

    // MARK: - Beat times from R-R intervals

    /// Beats every 0.83 s (not commensurate with the 1 s notification grid, like a real rhythm);
    /// a notification every second carries the intervals completed since
    /// the previous one and arrives 20 ms after it was due.
    private func packets(beats: [Double], notifyEvery: Double = 1.0, latency: Double = 0.02,
                         from start: Double, to end: Double) -> [StrapHeartRatePacket] {
        var out = [StrapHeartRatePacket]()
        var t = start
        var last = 0
        while t <= end {
            var rr = [Double]()
            while last + 1 < beats.count, beats[last + 1] <= t {
                rr.append(beats[last + 1] - beats[last])
                last += 1
            }
            out.append(StrapHeartRatePacket(receivedAt: t + latency, bpm: 75, sensorContact: .detected, rrIntervalsS: rr))
            t += notifyEvery
        }
        return out
    }

    func testBeatTimesKeepIntervalsAndLandJustBeforeTheirNotification() {
        let truth = (0..<80).map { 200 + Double($0) * 0.83 }
        let beats = RRBeatReconstruction.reconstruct(packets: packets(beats: truth, from: 200.5, to: 262))
        XCTAssertEqual(beats.count, 74)
        XCTAssertEqual(Set(beats.map(\.segment)), [0])
        for (b, t) in zip(beats, truth.dropFirst()) {
            XCTAssertEqual(b.rrS, 0.83, accuracy: 1e-9)
            XCTAssertGreaterThanOrEqual(b.beatUptimeS, t - 1e-9)
            XCTAssertLessThan(b.beatUptimeS, t + 0.1)
        }
    }

    func testAReceiveGapStartsANewIndependentlyAnchoredSegment() {
        let truth = (0..<80).map { 200 + Double($0) * 0.83 }
        var p = packets(beats: truth, from: 200.5, to: 262)
        // Contact lost for 5 s: those notifications carry no intervals, and the first one after
        // carries only the interval that ended after contact returned.
        for i in p.indices where p[i].receivedAt > 220 && p[i].receivedAt < 226 {
            p[i].rrIntervalsS = []
            p[i].sensorContact = .notDetected
        }
        let beats = RRBeatReconstruction.reconstruct(packets: p)
        XCTAssertEqual(Set(beats.map(\.segment)), [0, 1])
        for b in beats {
            let nearest = truth.min { abs($0 - b.beatUptimeS) < abs($1 - b.beatUptimeS) }!
            XCTAssertEqual(b.beatUptimeS, nearest, accuracy: 0.1)
        }
    }
}

/// Deterministic generator so the fit tests do not depend on luck.
struct LCG {
    var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func unit() -> Double {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return Double(state >> 11) / Double(1 << 53)
    }
}
