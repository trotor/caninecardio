import CardioCore
import XCTest
@testable import SignalProcessing

final class HeartRateInterpretationTests: XCTestCase {

    /// Live analysis of `seconds` of beats at `bpm`, optionally modulated by breathing.
    private func live(bpm: Double, seconds: Double = 120, rsaFraction: Double = 0, breathsPerMin: Double = 20,
                      jitterMs: Double = 0, subject: MonitorSubject = .dogMedium) -> LiveHRV {
        var packets = [StrapHeartRatePacket]()
        var t = 1000.0, lcg: UInt64 = 1
        let end = t + seconds
        while t < end {
            lcg = lcg &* 6364136223846793005 &+ 1442695040888963407
            let noise = (Double(lcg >> 11) / Double(1 << 53) - 0.5) * 2 * jitterMs
            let rr = 60 / bpm * (1 + rsaFraction * sin(2 * .pi * breathsPerMin / 60 * t)) + noise / 1000
            t += rr
            packets.append(StrapHeartRatePacket(receivedAt: t + 0.01, bpm: Int(bpm), sensorContact: .detected, rrIntervalsS: [rr]))
        }
        return HRVAnalysis.analyze(packets: packets, windowS: seconds, now: t + 0.01, profile: subject.profile)!
    }

    private func findings(_ l: LiveHRV?, latestBPM: Int? = 80, contact: SensorContact? = .detected, age: Double? = 0.5,
                          windowS: Double = 120, subject: MonitorSubject = .dogMedium, humanAge: Int = 40) -> [Finding] {
        HeartRateInterpretation.findings(live: l, latestBPM: latestBPM, contact: contact, dataAgeS: age,
                                         windowS: windowS, subject: subject, humanAgeYears: humanAge)
    }

    private func ids(_ f: [Finding]) -> Set<String> { Set(f.map(\.id)) }

    func testNoSkinContactAndStaleDataAreReportedFirst() {
        let f = findings(nil, contact: .notDetected, age: 12)
        XCTAssertEqual(f.first?.level, .quality)
        XCTAssertTrue(ids(f).isSuperset(of: ["quality.contact", "quality.stale"]))
    }

    func testRestingRateInsideTheSubjectRangeIsTypical() throws {
        let range = MonitorSubject.dogMedium.restingRangeBPM
        let mid = (range.lowerBound + range.upperBound) / 2
        let f = findings(live(bpm: mid))
        let rate = try XCTUnwrap(f.first { $0.id.hasPrefix("rate.") })
        XCTAssertEqual(rate.id, "rate.inRange")
        XCTAssertEqual(rate.level, .typical)
    }

    func testRateAboveAndBelowTheRangeAreNamedWithoutDiagnosing() throws {
        let range = MonitorSubject.dogLarge.restingRangeBPM
        let above = findings(live(bpm: range.upperBound + 30, subject: .dogLarge), subject: .dogLarge)
        XCTAssertTrue(ids(above).contains("rate.above"))
        let below = findings(live(bpm: range.lowerBound - 15, subject: .dogLarge), subject: .dogLarge)
        XCTAssertTrue(ids(below).contains("rate.below"))
        for f in above + below {
            XCTAssertFalse(f.detail.lowercased().contains("diagnos"), "findings describe, they do not diagnose")
        }
    }

    func testBreathingLinkedVariationIsRecognisedAsSinusArrhythmia() throws {
        let f = findings(live(bpm: 80, rsaFraction: 0.15, breathsPerMin: 20))
        let rsa = try XCTUnwrap(f.first { $0.id == "rhythm.rsa" })
        XCTAssertEqual(rsa.level, .typical)
        XCTAssertTrue(rsa.detail.contains("20"), rsa.detail)
    }

    func testFastBreathingEstimateInADogIsFlaggedWithTheRestingCaveat() throws {
        let f = findings(live(bpm: 100, rsaFraction: 0.15, breathsPerMin: 40))
        let resp = try XCTUnwrap(f.first { $0.id == "resp.dogFast" })
        XCTAssertEqual(resp.level, .attention)
        XCTAssertTrue(resp.detail.contains("sleep") || resp.detail.contains("rest"))
    }

    func testFlatRhythmInADogIsNoted() {
        let f = findings(live(bpm: 150, jitterMs: 2))
        XCTAssertTrue(ids(f).contains("rhythm.lowVariability"))
        XCTAssertFalse(ids(f).contains("rhythm.rsa"))
    }

    func testPrematurePatternIsCountedWithBothExplanations() throws {
        var packets = [StrapHeartRatePacket]()
        var t = 0.0
        for k in 0..<120 {
            var rr = [0.8]
            if k == 40 || k == 80 { rr = [0.48, 1.12] }
            for v in rr { t += v }
            packets.append(StrapHeartRatePacket(receivedAt: t + 0.01, bpm: 75, sensorContact: .detected, rrIntervalsS: rr))
        }
        let l = HRVAnalysis.analyze(packets: packets, windowS: 120, now: t + 0.01, profile: .dog)
        let f = try XCTUnwrap(findings(l).first { $0.id == "rhythm.premature" })
        XCTAssertTrue(f.detail.contains("2"))
        XCTAssertTrue(f.detail.lowercased().contains("detection"), "must mention that it can be a detection error")
    }

    func testHumanFindingsUseAgeBasedMaximumAndZones() throws {
        // Tanaka: 208 − 0.7 × 40 = 180/min; 135/min is 75 % of it.
        let f = findings(live(bpm: 135, subject: .human), latestBPM: 135, subject: .human, humanAge: 40)
        let zone = try XCTUnwrap(f.first { $0.id == "human.zone" })
        XCTAssertTrue(zone.detail.contains("180"), zone.detail)
        XCTAssertTrue(zone.detail.contains("75"), zone.detail)
    }

    func testBreathingFasterThanHalfTheHeartRateIsNotReportedAsFast() {
        // 40 breaths/min at 60 beats/min is above the beat-sampling limit (30/min) and aliases.
        let f = findings(live(bpm: 60, rsaFraction: 0.15, breathsPerMin: 40))
        XCTAssertFalse(ids(f).contains("resp.dogFast"))
        if let rsa = f.first(where: { $0.id == "rhythm.rsa" }) {
            XCTAssertTrue(rsa.detail.contains("half the heart rate"), "aliasing caveat: \(rsa.detail)")
        }
    }

    func testSpectralBalanceIsShownForAFullTwoMinuteWindow() {
        let f = findings(live(bpm: 80, seconds: 120, rsaFraction: 0.1), windowS: 120)
        XCTAssertTrue(ids(f).contains("rhythm.lfhf"))
    }

    func testLowVVTIDuringAFastRhythmIsNotRaisedToAttention() throws {
        let f = findings(live(bpm: 170, jitterMs: 2))
        let vvti = try XCTUnwrap(f.first { $0.id == "rhythm.vvti" })
        XCTAssertEqual(vvti.level, .info)
        XCTAssertTrue(vvti.detail.contains("rest"), vvti.detail)
    }

    func testLowVVTIAtARestingRateIsRaisedToAttention() throws {
        let f = findings(live(bpm: 90, jitterMs: 2))
        let vvti = try XCTUnwrap(f.first { $0.id == "rhythm.vvti" })
        XCTAssertEqual(vvti.level, .attention)
    }

    func testEveryNonQualityFindingNamesASource() {
        let all = findings(live(bpm: 80, rsaFraction: 0.15)) + findings(live(bpm: 150, jitterMs: 2))
            + findings(live(bpm: 70, subject: .human), subject: .human)
        // Trend and window-filling notes describe this recording only and cite nothing.
        let unsourced: Set<String> = ["rate.rising", "rate.falling", "quality.filling"]
        for f in all where f.level != .quality && !unsourced.contains(f.id) {
            XCTAssertNotNil(f.source, f.id)
        }
    }
}
