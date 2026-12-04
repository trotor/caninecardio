import CardioCore
import XCTest
@testable import Acquisition

final class StrapCaptureTests: XCTestCase {
    private func hr(_ rr: [Double]) -> HeartRateMeasurement {
        HeartRateMeasurement(bpm: 60, sensorContact: .detected, energyExpendedKJ: nil, rrIntervalsS: rr)
    }

    func testHeartRateHistoryIsKeptWithoutRecordingAndTrimmedToItsSpan() {
        let capture = StrapCapture(gate: CaptureGate())   // gate never opened: nothing is recorded
        for k in 0...1200 { capture.appendHeartRate(hr([1.0]), receivedAt: Double(k)) }
        let history = capture.heartRateHistory()
        XCTAssertEqual(history.first?.receivedAt, 1200 - StrapCapture.historyS)
        XCTAssertEqual(history.last?.receivedAt, 1200)
        XCTAssertEqual(capture.heartRateHistory(since: 1100).count, 101)
        XCTAssertTrue(capture.takeRecorded(window: nil).heartRate.isEmpty)
    }

    /// Frames of 73 samples on the strap clock at exactly 130 Hz, delivered with a varying
    /// Bluetooth latency (40–140 ms), as a real H10 does.
    private func feedJitteredFrames(_ capture: StrapCapture, frames: Int, sensorStartNs: UInt64 = 5_000_000_000,
                                    uptimeStart: Double = 100, seed: UInt64 = 7) {
        let n = 73, dt = 1.0 / 130
        var lcg = seed
        for k in 0..<frames {
            lcg = lcg &* 6364136223846793005 &+ 1442695040888963407
            let jitter = Double(lcg >> 11) / Double(1 << 53) * 0.1
            let lastSampleS = Double((k + 1) * n - 1) * dt
            let ts = sensorStartNs + UInt64((lastSampleS * 1e9).rounded())
            let samples = (0..<n).map { Int32(k * n + $0) }
            capture.appendECG(sensorTimeNs: ts, samplesMicroV: samples, receivedAt: uptimeStart + lastSampleS + 0.04 + jitter)
        }
    }

    func testLiveECGIsContinuousDespiteDeliveryJitter() {
        let capture = StrapCapture(gate: CaptureGate())
        feedJitteredFrames(capture, frames: 12)
        let live = capture.ecgLive.snapshot()
        XCTAssertEqual(live.channels[0], (0..<live.times.count).map { Double(Int(live.channels[0][0]) + $0) })
        for (a, b) in zip(live.times, live.times.dropFirst()) {
            XCTAssertEqual(b - a, 1.0 / 130, accuracy: LiveECGClock.maxStepPerFrameS + 0.0005,
                           "samples must be evenly spaced across frame boundaries")
        }
        // Placed on the receive clock with the smallest observed latency, never in the future.
        let lastReceived = 100 + Double(12 * 73 - 1) / 130 + 0.04
        XCTAssertLessThanOrEqual(live.times.last!, lastReceived + 0.1)
        XCTAssertGreaterThan(live.times.last!, lastReceived - 0.01)
    }

    func testLiveECGReanchorsAfterAReconnect() {
        let capture = StrapCapture(gate: CaptureGate())
        feedJitteredFrames(capture, frames: 4)
        // The strap restarted: its clock starts over and data arrives 30 s later.
        feedJitteredFrames(capture, frames: 2, sensorStartNs: 1_000_000_000, uptimeStart: 130, seed: 9)
        let latest = capture.ecgLive.latestTime!
        XCTAssertEqual(latest, 130 + Double(2 * 73 - 1) / 130 + 0.04, accuracy: 0.11)
    }

    func testResetClearsHistory() {
        let capture = StrapCapture(gate: CaptureGate())
        capture.appendHeartRate(hr([1.0]), receivedAt: 1)
        capture.resetLive()
        XCTAssertTrue(capture.heartRateHistory().isEmpty)
    }
}
