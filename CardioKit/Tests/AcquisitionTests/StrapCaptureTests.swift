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

    func testResetClearsHistory() {
        let capture = StrapCapture(gate: CaptureGate())
        capture.appendHeartRate(hr([1.0]), receivedAt: 1)
        capture.resetLive()
        XCTAssertTrue(capture.heartRateHistory().isEmpty)
    }
}
