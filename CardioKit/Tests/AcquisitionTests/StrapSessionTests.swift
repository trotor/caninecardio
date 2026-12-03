import CardioCore
import Storage
import XCTest
@testable import Acquisition

/// Test double for the Polar H10: once connected it sends 130 Hz ECG frames of 26 samples
/// (every 0.2 s) and a heart-rate notification with one 0.5 s interval every 0.5 s. Its clock
/// is the uptime clock shifted by an arbitrary epoch. Never used by the app.
@MainActor
final class FakeStrapSource: ReferenceStrapSource {
    var sendsData = true
    private(set) var connectCount = 0
    private(set) var disconnectCount = 0
    private var task: Task<Void, Never>?
    private(set) var status = StrapStatus()

    func connect(capture: StrapCapture) {
        connectCount += 1
        guard sendsData else {
            status.state = .searching
            return
        }
        status = StrapStatus(state: .streaming, deviceName: "Polar H10 FAKE", controlPointMessage: "start ECG: success (code 0)")
        task = Task.detached {
            let epochNs: UInt64 = 600_000_000_000_000_000
            var nextECG = ProcessInfo.processInfo.systemUptime + 0.2
            var nextHR = nextECG + 0.3
            while !Task.isCancelled {
                let now = ProcessInfo.processInfo.systemUptime
                if now >= nextECG {
                    capture.appendECG(sensorTimeNs: epochNs + UInt64((nextECG * 1e9).rounded()),
                                      samplesMicroV: (0..<26).map { Int32($0) }, receivedAt: now)
                    nextECG += 0.2
                }
                if now >= nextHR {
                    capture.appendHeartRate(HeartRateMeasurement(bpm: 120, sensorContact: .detected,
                                                                 energyExpendedKJ: nil, rrIntervalsS: [0.5]),
                                            receivedAt: now)
                    nextHR += 0.5
                }
                try? await Task.sleep(for: .milliseconds(10))
            }
        }
    }

    func disconnect() {
        disconnectCount += 1
        task?.cancel()
        task = nil
        status = StrapStatus()
    }
}

@MainActor
final class StrapSessionTests: XCTestCase {
    var root: URL!
    var store: SessionStore!

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("MS-\(UUID().uuidString)")
        store = SessionStore(root: root)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func makeSession(strap: FakeStrapSource?) -> MeasurementSession {
        let s = MeasurementSession(motion: FakeMotionSource(), audio: nil, store: store,
                                   deviceInfo: DeviceInfo(modelIdentifier: "test", systemName: "test", systemVersion: "0"),
                                   appVersion: "test", strap: strap)
        s.configuration.recordAudio = false
        s.configuration.startDelayS = 0
        s.configuration.durationS = 1.0
        return s
    }

    private func waitUntil(_ timeout: Double = 8, _ condition: () -> Bool) async {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() && Date() < deadline { try? await Task.sleep(for: .milliseconds(20)) }
    }

    func testStrapDataIsSavedWithTheRecording() async throws {
        let strap = FakeStrapSource()
        let session = makeSession(strap: strap)
        session.connectStrap()
        XCTAssertTrue(session.strapEnabled)
        XCTAssertEqual(session.strapStatus?.state, .streaming)
        try await Task.sleep(for: .milliseconds(600))   // some data before the recording starts
        session.record()
        await waitUntil { session.lastSaved != nil }
        let meta = try XCTUnwrap(session.lastSaved)
        XCTAssertEqual(meta.endReason, .completed)
        let strapInfo = try XCTUnwrap(meta.referenceStrap)
        XCTAssertEqual(strapInfo.deviceName, "Polar H10 FAKE")
        let ecg = try XCTUnwrap(strapInfo.ecg)
        // 1 s at 130 Hz; the late-delivery wait must cover the frame that closes the window.
        XCTAssertEqual(ecg.sampleCount, 130, accuracy: 4)
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(strapInfo.rr).intervalCount, 1)
        XCTAssertTrue(strapInfo.notes.contains("start ECG: success (code 0)"))

        let loaded = try store.load(id: meta.id)
        XCTAssertTrue(Set(loaded.exportURLs.map(\.lastPathComponent)).isSuperset(of: ["polar_ecg.csv", "polar_rr.csv"]))
        // The strap stays connected between recordings.
        XCTAssertEqual(strap.disconnectCount, 0)
        XCTAssertGreaterThan(session.liveStatus().strapECGRateHz ?? 0, 100)
    }

    func testRecordingSucceedsWhenTheStrapSendsNothing() async throws {
        let strap = FakeStrapSource()
        strap.sendsData = false
        let session = makeSession(strap: strap)
        session.connectStrap()
        session.record()
        await waitUntil { session.lastSaved != nil }
        let meta = try XCTUnwrap(session.lastSaved)
        XCTAssertEqual(meta.endReason, .completed)
        XCTAssertEqual(session.phase, .idle)
        let strapInfo = try XCTUnwrap(meta.referenceStrap)
        XCTAssertNil(strapInfo.ecg)
        XCTAssertTrue(strapInfo.notes.contains { $0.contains("No ECG frames") })
        XCTAssertNotNil(try store.load(id: meta.id).accelerometer)
    }

    func testNoStrapMeansNoStrapMetadata() async throws {
        let session = makeSession(strap: FakeStrapSource())
        session.record()
        await waitUntil { session.lastSaved != nil }
        XCTAssertNil(try XCTUnwrap(session.lastSaved).referenceStrap)
    }

    func testDisconnectStopsTheStrapAndBackgroundingReconnectsOnReturn() {
        let strap = FakeStrapSource()
        let session = makeSession(strap: strap)
        session.connectStrap()
        // Becoming active without having been in the background (e.g. Control Centre) is a no-op.
        session.resumeStrapAfterBackground()
        XCTAssertEqual(strap.connectCount, 1)
        session.suspendStrapForBackground()
        XCTAssertEqual(strap.disconnectCount, 1)
        XCTAssertTrue(session.strapEnabled)
        session.resumeStrapAfterBackground()
        XCTAssertEqual(strap.connectCount, 2)
        session.disconnectStrap()
        XCTAssertFalse(session.strapEnabled)
        XCTAssertEqual(strap.disconnectCount, 2)
        session.resumeStrapAfterBackground()
        XCTAssertEqual(strap.connectCount, 2)
    }
}
