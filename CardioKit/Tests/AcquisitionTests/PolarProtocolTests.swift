import CardioCore
import XCTest
@testable import Acquisition

/// Byte-level tests for the Bluetooth Heart Rate Measurement characteristic (0x2A37) and the
/// Polar Measurement Data (PMD) service. Command bytes follow polar-ble-sdk's
/// PmdControlPointCommand/PmdSetting serialisation; the ECG frame layout follows its
/// PmdDataFrame/EcgData parsers.
final class PolarProtocolTests: XCTestCase {

    // MARK: - Heart Rate Measurement (0x2A37)

    func testHeartRateWithContactAndOneRRInterval() throws {
        // flags 0x16: 8-bit HR, contact supported + detected, RR present. 72 bpm, RR 1024/1024 s.
        let m = try XCTUnwrap(HeartRateMeasurement.parse([0x16, 72, 0x00, 0x04]))
        XCTAssertEqual(m.bpm, 72)
        XCTAssertEqual(m.sensorContact, .detected)
        XCTAssertNil(m.energyExpendedKJ)
        XCTAssertEqual(m.rrIntervalsS, [1.0])
    }

    func testHeartRateWithSeveralRRIntervalsInOrder() throws {
        let m = try XCTUnwrap(HeartRateMeasurement.parse([0x16, 60, 0x00, 0x04, 0x00, 0x02, 0x33, 0x03]))
        XCTAssertEqual(m.rrIntervalsS, [1.0, 0.5, 819.0 / 1024.0])
    }

    func testSixteenBitHeartRateWithoutContactSupport() throws {
        let m = try XCTUnwrap(HeartRateMeasurement.parse([0x01, 0x2C, 0x01]))
        XCTAssertEqual(m.bpm, 300)
        XCTAssertEqual(m.sensorContact, .notSupported)
        XCTAssertEqual(m.rrIntervalsS, [])
    }

    func testContactSupportedButNotDetected() throws {
        let m = try XCTUnwrap(HeartRateMeasurement.parse([0x04, 0]))
        XCTAssertEqual(m.sensorContact, .notDetected)
    }

    func testEnergyExpendedFieldIsSkippedBeforeRRIntervals() throws {
        let m = try XCTUnwrap(HeartRateMeasurement.parse([0x18, 80, 0x10, 0x00, 0x00, 0x04]))
        XCTAssertEqual(m.energyExpendedKJ, 16)
        XCTAssertEqual(m.rrIntervalsS, [1.0])
    }

    func testTruncatedHeartRateMeasurementIsRejected() {
        XCTAssertNil(HeartRateMeasurement.parse([]))
        XCTAssertNil(HeartRateMeasurement.parse([0x01, 0x10]))        // 16-bit HR needs 2 bytes
        XCTAssertNil(HeartRateMeasurement.parse([0x18, 80, 0x10]))    // energy field cut short
    }

    func testTrailingHalfRRIntervalIsIgnored() throws {
        let m = try XCTUnwrap(HeartRateMeasurement.parse([0x10, 70, 0x00, 0x04, 0x01]))
        XCTAssertEqual(m.rrIntervalsS, [1.0])
    }

    // MARK: - PMD commands

    func testStartECGCommandBytes() {
        // [start, online ECG, sampleRate TLV 130, resolution TLV 14], little-endian values.
        XCTAssertEqual(PolarPMD.startECGCommand(sampleRateHz: 130, resolutionBits: 14),
                       [0x02, 0x00, 0x00, 0x01, 0x82, 0x00, 0x01, 0x01, 0x0E, 0x00])
    }

    func testStopECGCommandBytes() {
        XCTAssertEqual(PolarPMD.stopECGCommand, [0x03, 0x00])
    }

    // MARK: - PMD control point responses

    func testSuccessfulStartResponse() throws {
        let r = try XCTUnwrap(PolarPMD.ControlPointResponse.parse([0xF0, 0x02, 0x00, 0x00, 0x00, 0x05, 0x01, 0x00, 0x00, 0x80, 0x3F]))
        XCTAssertEqual(r.opCode, 0x02)
        XCTAssertEqual(r.measurementType, 0x00)
        XCTAssertEqual(r.status, 0)
        XCTAssertTrue(r.isSuccess)
        XCTAssertTrue(r.measurementIsActive)
    }

    func testAlreadyStreamingCountsAsActive() throws {
        let r = try XCTUnwrap(PolarPMD.ControlPointResponse.parse([0xF0, 0x02, 0x00, 0x06]))
        XCTAssertFalse(r.isSuccess)
        XCTAssertTrue(r.measurementIsActive)
    }

    func testErrorResponseIsDescribedWithItsCode() throws {
        let r = try XCTUnwrap(PolarPMD.ControlPointResponse.parse([0xF0, 0x02, 0x00, 0x0A]))
        XCTAssertFalse(r.measurementIsActive)
        XCTAssertEqual(r.description, "start ECG: invalid MTU (code 10)")
    }

    func testNonResponseControlPointValuesAreIgnored() {
        XCTAssertNil(PolarPMD.ControlPointResponse.parse([0x0F, 0x01, 0x00]))   // feature read
        XCTAssertNil(PolarPMD.ControlPointResponse.parse([0xF0, 0x02, 0x00]))   // too short
    }

    // MARK: - PMD ECG data frames

    private func frame(ts: UInt64, type: UInt8 = 0x00, frameType: UInt8 = 0x00, payload: [UInt8]) -> [UInt8] {
        [type] + withUnsafeBytes(of: ts.littleEndian, Array.init) + [frameType] + payload
    }

    func testECGFrameDecodesTimestampAndSigned24BitMicrovolts() throws {
        let bytes = frame(ts: 0x0102_0304_0506_0708, payload: [0x64, 0x00, 0x00, 0x9C, 0xFF, 0xFF, 0x45, 0x23, 0x01])
        let f = try PolarPMD.parseECGFrame(bytes)
        XCTAssertEqual(f.sensorTimeNs, 0x0102_0304_0506_0708)
        XCTAssertEqual(f.samplesMicroV, [100, -100, 0x012345])
    }

    func testECGFrameRejectsOtherMeasurementTypes() {
        XCTAssertThrowsError(try PolarPMD.parseECGFrame(frame(ts: 1, type: 0x02, payload: [0, 0, 0]))) {
            XCTAssertEqual($0 as? PolarPMD.FrameError, .notECG(measurementType: 2))
        }
    }

    func testECGFrameRejectsCompressedFrames() {
        XCTAssertThrowsError(try PolarPMD.parseECGFrame(frame(ts: 1, frameType: 0x80, payload: [0, 0, 0]))) {
            XCTAssertEqual($0 as? PolarPMD.FrameError, .unsupportedFrameType(0x80))
        }
    }

    func testECGFrameRejectsBadLengths() {
        XCTAssertThrowsError(try PolarPMD.parseECGFrame([0x00, 0x01])) {
            XCTAssertEqual($0 as? PolarPMD.FrameError, .tooShort(2))
        }
        XCTAssertThrowsError(try PolarPMD.parseECGFrame(frame(ts: 1, payload: [0, 0, 0, 0]))) {
            XCTAssertEqual($0 as? PolarPMD.FrameError, .badPayloadLength(4))
        }
        XCTAssertThrowsError(try PolarPMD.parseECGFrame(frame(ts: 1, payload: []))) {
            XCTAssertEqual($0 as? PolarPMD.FrameError, .badPayloadLength(0))
        }
    }
}
