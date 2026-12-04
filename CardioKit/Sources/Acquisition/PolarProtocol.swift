import CardioCore
import Foundation

/// Bluetooth SIG Heart Rate Measurement characteristic (0x2A37).
///
/// Layout: flags, heart rate (uint8 or uint16), optional energy expended (uint16), then zero or
/// more R-R intervals (uint16, units of 1/1024 s). All multi-byte values are little-endian.
public struct HeartRateMeasurement: Sendable, Equatable {
    public var bpm: Int
    public var sensorContact: SensorContact
    public var energyExpendedKJ: Int?
    public var rrIntervalsS: [Double]

    public init(bpm: Int, sensorContact: SensorContact, energyExpendedKJ: Int? = nil, rrIntervalsS: [Double]) {
        self.bpm = bpm
        self.sensorContact = sensorContact
        self.energyExpendedKJ = energyExpendedKJ
        self.rrIntervalsS = rrIntervalsS
    }

    public static func parse(_ b: [UInt8]) -> HeartRateMeasurement? {
        guard let flags = b.first else { return nil }
        var i = 1
        func u16() -> Int? {
            guard i + 1 < b.count else { return nil }
            defer { i += 2 }
            return Int(b[i]) | Int(b[i + 1]) << 8
        }
        let bpm: Int
        if flags & 0x01 != 0 {
            guard let v = u16() else { return nil }
            bpm = v
        } else {
            guard i < b.count else { return nil }
            bpm = Int(b[i])
            i += 1
        }
        let contact: SensorContact = flags & 0x04 == 0 ? .notSupported : (flags & 0x02 != 0 ? .detected : .notDetected)
        var energy: Int?
        if flags & 0x08 != 0 {
            guard let v = u16() else { return nil }
            energy = v
        }
        var rr = [Double]()
        if flags & 0x10 != 0 {
            while let v = u16() { rr.append(Double(v) / 1024) }
        }
        return HeartRateMeasurement(bpm: bpm, sensorContact: contact, energyExpendedKJ: energy, rrIntervalsS: rr)
    }
}

/// Polar Measurement Data (PMD) service, as used by the Polar H10 for raw ECG.
///
/// Byte layouts follow the open-source polar-ble-sdk (PmdControlPointCommand, PmdSetting,
/// PmdControlPointResponse, PmdDataFrame, EcgData).
public enum PolarPMD {
    public static let serviceUUID = "FB005C80-02E7-F387-1CAD-8ACD2D8DF0C8"
    public static let controlPointUUID = "FB005C81-02E7-F387-1CAD-8ACD2D8DF0C8"
    public static let dataUUID = "FB005C82-02E7-F387-1CAD-8ACD2D8DF0C8"

    /// The H10's only ECG setting: 130 Hz, 14-bit.
    public static let h10ECGSampleRateHz = 130
    public static let h10ECGResolutionBits = 14

    static let ecgMeasurementType: UInt8 = 0x00
    static let responseCode: UInt8 = 0xF0

    /// Start an online (streamed) ECG measurement: op 0x02, type, then settings as
    /// `[setting type][count = 1][uint16 LE value]`.
    public static func startECGCommand(sampleRateHz: Int = h10ECGSampleRateHz,
                                       resolutionBits: Int = h10ECGResolutionBits) -> [UInt8] {
        [0x02, ecgMeasurementType,
         0x00, 0x01, UInt8(sampleRateHz & 0xFF), UInt8(sampleRateHz >> 8 & 0xFF),
         0x01, 0x01, UInt8(resolutionBits & 0xFF), UInt8(resolutionBits >> 8 & 0xFF)]
    }

    public static let stopECGCommand: [UInt8] = [0x03, ecgMeasurementType]

    /// A control point response: `[0xF0, op code, measurement type, status, more?, parameters…]`.
    public struct ControlPointResponse: Sendable, Equatable, CustomStringConvertible {
        public var opCode: UInt8
        public var measurementType: UInt8
        public var status: UInt8

        public static func parse(_ b: [UInt8]) -> ControlPointResponse? {
            guard b.count >= 4, b[0] == PolarPMD.responseCode else { return nil }
            return ControlPointResponse(opCode: b[1], measurementType: b[2], status: b[3])
        }

        public var isSuccess: Bool { status == 0 }
        /// Success, or "already in state" in reply to a start request.
        public var measurementIsActive: Bool { opCode == 0x02 && (status == 0 || status == 6) }

        public var description: String {
            let op = switch opCode {
            case 0x01: "get settings"
            case 0x02: "start"
            case 0x03: "stop"
            default: "op \(opCode)"
            }
            let type = measurementType == PolarPMD.ecgMeasurementType ? "ECG" : "type \(measurementType)"
            return "\(op) \(type): \(Self.statusText(status)) (code \(status))"
        }

        static func statusText(_ code: UInt8) -> String {
            switch code {
            case 0: "success"
            case 1: "invalid op code"
            case 2: "invalid measurement type"
            case 3: "not supported"
            case 4: "invalid length"
            case 5: "invalid parameter"
            case 6: "already in state"
            case 7: "invalid resolution"
            case 8: "invalid sample rate"
            case 9: "invalid range"
            case 10: "invalid MTU"
            case 11: "invalid number of channels"
            case 12: "invalid state"
            case 13: "device in charger"
            default: "error"
            }
        }
    }

    public enum FrameError: Error, Equatable {
        case tooShort(Int)
        case notECG(measurementType: UInt8)
        case unsupportedFrameType(UInt8)
        case badPayloadLength(Int)
    }

    /// Byte order of the 3-byte ECG samples. Everything else in PMD is little-endian; this is
    /// kept as one named constant because it has not yet been confirmed on a real strap.
    static let ecgSamplesAreLittleEndian = true

    /// ECG data frame: `[type][timestamp uint64 LE, ns][frame type][samples…]`. The H10 sends
    /// uncompressed frame type 0 with signed 24-bit samples in microvolts. The timestamp belongs
    /// to the last sample. The sample count depends on the negotiated MTU.
    public static func parseECGFrame(_ b: [UInt8]) throws(FrameError) -> (sensorTimeNs: UInt64, samplesMicroV: [Int32]) {
        guard b.count >= 10 else { throw .tooShort(b.count) }
        let type = b[0] & 0x3F
        guard type == ecgMeasurementType else { throw .notECG(measurementType: type) }
        guard b[9] == 0x00 else { throw .unsupportedFrameType(b[9]) }
        var ts: UInt64 = 0
        for k in 0..<8 { ts |= UInt64(b[1 + k]) << (8 * k) }
        let payload = b.count - 10
        guard payload > 0, payload % 3 == 0 else { throw .badPayloadLength(payload) }
        var samples = [Int32]()
        samples.reserveCapacity(payload / 3)
        var i = 10
        while i < b.count {
            let (lo, mid, hi) = ecgSamplesAreLittleEndian ? (b[i], b[i + 1], b[i + 2]) : (b[i + 2], b[i + 1], b[i])
            let raw = UInt32(lo) | UInt32(mid) << 8 | UInt32(hi) << 16
            samples.append(Int32(bitPattern: raw << 8) >> 8)   // sign-extend 24 → 32 bits
            i += 3
        }
        return (ts, samples)
    }
}
