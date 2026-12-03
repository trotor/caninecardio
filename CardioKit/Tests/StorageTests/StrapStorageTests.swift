import CardioCore
import XCTest
@testable import Storage

final class StrapStorageTests: XCTestCase {
    var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("CardioKitTests-\(UUID().uuidString)")
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    /// Strap clock starts at an arbitrary epoch; strap time s corresponds to uptime 990 + s.
    /// ECG frames of 65 samples (0.5 s at 130 Hz) arrive 30 ms after their last sample;
    /// heart-rate notifications every second report 0.8 s beats.
    private func strapData(from: Double = 990, to: Double = 1070)
        -> (ecg: [StrapECGFrame], hr: [StrapHeartRatePacket]) {
        let epoch: UInt64 = 700_000_000_000_000_000
        var ecg = [StrapECGFrame](), hr = [StrapHeartRatePacket]()
        var k = 1
        while from + Double(k) * 0.5 <= to {
            let lastSampleUptime = from + Double(k) * 0.5
            ecg.append(StrapECGFrame(sensorTimeNs: epoch + UInt64(((lastSampleUptime - 990) * 1e9).rounded()),
                                     receivedAt: lastSampleUptime + 0.03,
                                     samplesMicroV: (0..<65).map { Int32($0 * 10 - 300) }))
            k += 1
        }
        var t = from + 1
        while t <= to {
            hr.append(StrapHeartRatePacket(receivedAt: t + 0.02, bpm: 75, sensorContact: .detected, rrIntervalsS: [0.8]))
            t += 0.8
        }
        return (ecg, hr)
    }

    func testRecordingIsMappedToUptimeAndTrimmedToTheWindow() throws {
        let (ecg, hr) = strapData()
        let rec = StrapRecording.build(deviceName: "Polar H10 TEST", ecgFrames: ecg, heartRatePackets: hr,
                                       window: 1000...1060, notes: [])
        XCTAssertFalse(rec.ecgRows.isEmpty)
        XCTAssertTrue(rec.ecgRows.allSatisfy { (1000...1060).contains($0.uptimeS) })
        // 60 s at 130 Hz.
        XCTAssertEqual(rec.ecgRows.count, 7800, accuracy: 2)
        // Mapped times sit on the lower envelope: the constant 30 ms latency is absorbed.
        let first = rec.ecgRows[0]
        XCTAssertEqual(first.uptimeS, Double(first.sensorTimeNs - Int64(700_000_000_000_000_000)) / 1e9 + 990 + 0.03, accuracy: 1e-6)

        let info = try XCTUnwrap(rec.info.ecg)
        XCTAssertEqual(info.fileName, "polar_ecg.csv")
        XCTAssertEqual(info.sampleCount, rec.ecgRows.count)
        XCTAssertEqual(info.frameGapCount, 0)
        XCTAssertEqual(info.nominalSampleRateHz, 130)
        XCTAssertEqual(try XCTUnwrap(info.effectiveSampleRateHz), 130, accuracy: 0.01)
        XCTAssertEqual(info.clockMapping?.method, .linearLowerEnvelope)
        XCTAssertEqual(try XCTUnwrap(info.clockMapping?.driftPPM), 0, accuracy: 1)

        XCTAssertTrue(rec.rrRows.allSatisfy { (1000...1060).contains($0.beatUptimeS) })
        XCTAssertEqual(rec.rrRows.count, 75, accuracy: 1)
        XCTAssertEqual(rec.info.rr?.fileName, "polar_rr.csv")
        XCTAssertEqual(rec.info.rr?.intervalCount, rec.rrRows.count)
        XCTAssertEqual(rec.info.deviceName, "Polar H10 TEST")
    }

    func testLostFramesAreCountedAndNoted() throws {
        var (ecg, hr) = strapData()
        ecg.removeSubrange(40..<44)   // 2 s of frames lost inside the window
        let rec = StrapRecording.build(deviceName: "x", ecgFrames: ecg, heartRatePackets: hr, window: 1000...1060, notes: [])
        XCTAssertEqual(rec.info.ecg?.frameGapCount, 1)
        XCTAssertTrue(rec.info.notes.contains { $0.contains("1 gap") })
        XCTAssertEqual(rec.ecgRows.count, 7800 - 4 * 65, accuracy: 2)
        XCTAssertEqual(rec.info.ecg?.clockMapping?.method, .linearLowerEnvelope)
    }

    func testRecordingWithoutECGKeepsIntervalsAndSaysWhy() {
        let (_, hr) = strapData()
        let rec = StrapRecording.build(deviceName: "Polar H10 TEST", ecgFrames: [], heartRatePackets: hr,
                                       window: 1000...1060, notes: ["start ECG: invalid MTU (code 10)"])
        XCTAssertNil(rec.info.ecg)
        XCTAssertNotNil(rec.info.rr)
        XCTAssertTrue(rec.info.notes.contains("start ECG: invalid MTU (code 10)"))
        XCTAssertTrue(rec.info.notes.contains { $0.contains("No ECG frames") })
    }

    func testCSVHeadersAndRows() throws {
        let (ecg, hr) = strapData()
        let rec = StrapRecording.build(deviceName: "x", ecgFrames: ecg, heartRatePackets: hr, window: 1000...1060, notes: [])
        let ecgText = StrapCSV.encodeECG(rec.ecgRows, referenceUptimeS: 1000)
        let ecgLines = ecgText.split(separator: "\n")
        XCTAssertEqual(ecgLines[0], "index,t_rel_s,t_uptime_s,sensor_time_ns,frame_index,received_uptime_s,ecg_uv")
        XCTAssertEqual(ecgLines.count, rec.ecgRows.count + 1)
        let r0 = ecgLines[1].split(separator: ",")
        XCTAssertEqual(r0.count, 7)
        XCTAssertEqual(Double(r0[1])!, rec.ecgRows[0].uptimeS - 1000, accuracy: 1e-6)
        XCTAssertEqual(Int64(r0[3]), rec.ecgRows[0].sensorTimeNs)

        let rrText = StrapCSV.encodeRR(rec.rrRows, referenceUptimeS: 1000)
        let rrLines = rrText.split(separator: "\n")
        // t_rel_s is the beat time, so the file works directly with analyze_session.py --reference.
        XCTAssertEqual(rrLines[0], "index,t_rel_s,t_uptime_s,rr_s,segment,packet_index,received_uptime_s,hr_bpm,sensor_contact")
        XCTAssertTrue(rrLines[1].hasSuffix(",75,detected"))
    }

    func testFinalizeWritesStrapFilesAndExportsThem() throws {
        let store = SessionStore(root: root)
        let (ecg, hr) = strapData()
        let rec = StrapRecording.build(deviceName: "x", ecgFrames: ecg, heartRatePackets: hr, window: 1000...1060, notes: [])
        var meta = SessionMetadata(
            id: "S", isSynthetic: true, createdAt: Date(timeIntervalSince1970: 1_800_000_000), label: "", requestedDurationS: 60,
            recordedDurationS: 60, endReason: .completed, referenceUptimeS: 1000, requestedMotionRateHz: 100,
            accelerometer: nil, gyroscope: nil, audio: nil,
            device: DeviceInfo(modelIdentifier: "t", systemName: "t", systemVersion: "0"), appVersion: "t", notes: [])
        meta.referenceStrap = rec.info
        try store.finalize(metadata: meta, accelerometer: nil, gyroscope: nil, strap: rec)
        let loaded = try store.load(id: "S")
        XCTAssertEqual(loaded.metadata.referenceStrap, rec.info)
        XCTAssertEqual(Set(loaded.exportURLs.map(\.lastPathComponent)), ["metadata.json", "polar_ecg.csv", "polar_rr.csv"])
    }

    func testMetadataWithoutStrapStillDecodes() throws {
        let json = """
        {"formatVersion":1,"id":"old","isSynthetic":false,"createdAt":"2026-11-21T10:00:00Z","label":"",
         "requestedDurationS":60,"recordedDurationS":60,"endReason":"completed","referenceUptimeS":1,
         "clockDescription":"","requestedMotionRateHz":100,
         "device":{"modelIdentifier":"x","systemName":"iOS","systemVersion":"27"},"appVersion":"0.1.0 (1)","notes":[]}
        """
        let meta = try SessionStore.decoder.decode(SessionMetadata.self, from: Data(json.utf8))
        XCTAssertNil(meta.referenceStrap)
    }
}
