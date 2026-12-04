import CardioCore
import Foundation
import Synchronization

/// Connection state of the reference strap, polled by the UI.
public struct StrapStatus: Sendable, Equatable {
    public enum State: Sendable, Equatable {
        case disconnected
        /// Bluetooth off, not authorised, or not supported.
        case unavailable(String)
        case searching
        case connecting(String)
        /// Connected; heart rate flowing, ECG once the start command succeeds.
        case connected
        case streaming
    }

    public var state: State = .disconnected
    public var deviceName: String?
    /// Last PMD control point response, e.g. "start ECG: success (code 0)".
    public var controlPointMessage: String?

    public init(state: State = .disconnected, deviceName: String? = nil, controlPointMessage: String? = nil) {
        self.state = state
        self.deviceName = deviceName
        self.controlPointMessage = controlPointMessage
    }
}

/// Receives data from the reference strap's Bluetooth callbacks.
///
/// The strap is not on the uptime clock, so the shared `CaptureGate` cannot select its data by
/// sample time. Instead everything *received* from shortly before the window opens until a few
/// seconds after it closes is kept; it is mapped onto the uptime clock and trimmed when saved.
public final class StrapCapture: Sendable {
    public let gate: CaptureGate
    /// Live ECG (µV), placed on the receive time at the nominal rate; display only.
    public let ecgLive = LiveRingBuffer(capacity: 1000, channelCount: 1)
    /// Live heart rate: channel 0 = bpm, channel 1 = sensor contact (1 detected, 0 not, −1 unknown).
    public let heartRateLive = LiveRingBuffer(capacity: 60, channelCount: 2)

    /// Data received this long before the window opens can still contain in-window samples.
    public static let marginBeforeS = 1.0
    public static let marginAfterS = 3.0
    /// Heart-rate notifications kept for live monitoring, independent of recording.
    public static let historyS = 900.0

    private struct State {
        var ecg: [StrapECGFrame] = []
        var heartRate: [StrapHeartRatePacket] = []
        var history: [StrapHeartRatePacket] = []
        var events: [(t: Double, message: String)] = []
        var ecgFramesReceived = 0
        var heartRatePacketsReceived = 0
        var lastECGRange: ClosedRange<Int32>?
    }

    private let state = Mutex(State())

    public init(gate: CaptureGate) {
        self.gate = gate
    }

    private func keep(_ receivedAt: Double) -> Bool {
        guard let w = gate.current else { return false }
        return receivedAt >= w.lowerBound - Self.marginBeforeS && receivedAt <= w.upperBound + Self.marginAfterS
    }

    public func appendECG(sensorTimeNs: UInt64, samplesMicroV: [Int32], receivedAt: Double) {
        let n = samplesMicroV.count
        guard n > 0 else { return }
        let dt = 1.0 / Double(PolarPMD.h10ECGSampleRateHz)
        for (i, v) in samplesMicroV.enumerated() {
            ecgLive.append(t: receivedAt - Double(n - 1 - i) * dt, Double(v))
        }
        let keep = keep(receivedAt)
        let range = samplesMicroV.min()!...samplesMicroV.max()!
        state.withLock { s in
            s.ecgFramesReceived += 1
            s.lastECGRange = range
            if keep { s.ecg.append(StrapECGFrame(sensorTimeNs: sensorTimeNs, receivedAt: receivedAt, samplesMicroV: samplesMicroV)) }
        }
    }

    public func appendHeartRate(_ m: HeartRateMeasurement, receivedAt: Double) {
        let contact: Double = switch m.sensorContact {
        case .detected: 1
        case .notDetected: 0
        case .notSupported: -1
        }
        heartRateLive.append(t: receivedAt, Double(m.bpm), contact)
        let keep = keep(receivedAt)
        let packet = StrapHeartRatePacket(receivedAt: receivedAt, bpm: m.bpm, sensorContact: m.sensorContact,
                                          rrIntervalsS: m.rrIntervalsS)
        state.withLock { s in
            s.heartRatePacketsReceived += 1
            if keep { s.heartRate.append(packet) }
            s.history.append(packet)
            if let first = s.history.first, first.receivedAt < receivedAt - Self.historyS {
                s.history.removeAll { $0.receivedAt < receivedAt - Self.historyS }
            }
        }
    }

    /// Connection events (lost, reconnected, control point errors) to keep with a recording.
    public func reportEvent(_ message: String, at t: Double = ProcessInfo.processInfo.systemUptime) {
        state.withLock { $0.events.append((t, message)) }
    }

    /// Heart-rate notifications of the last `historyS` seconds received since `since`, oldest first.
    public func heartRateHistory(since: Double = -.infinity) -> [StrapHeartRatePacket] {
        state.withLock { s in
            guard let i = s.history.firstIndex(where: { $0.receivedAt >= since }) else { return [] }
            return Array(s.history[i...])
        }
    }

    public struct Counts: Sendable, Equatable {
        public var ecgFramesReceived: Int
        public var heartRatePacketsReceived: Int
        public var recordedECGFrames: Int
        public var lastECGRangeMicroV: ClosedRange<Int32>?
    }

    public var counts: Counts {
        state.withLock {
            Counts(ecgFramesReceived: $0.ecgFramesReceived, heartRatePacketsReceived: $0.heartRatePacketsReceived,
                   recordedECGFrames: $0.ecg.count, lastECGRangeMicroV: $0.lastECGRange)
        }
    }

    /// Returns the kept data and the events inside `window` (plus margins), and clears them.
    public func takeRecorded(window: ClosedRange<Double>?) -> (ecg: [StrapECGFrame], heartRate: [StrapHeartRatePacket], events: [String]) {
        state.withLock { s in
            let events = window.map { w in
                s.events.filter { $0.t >= w.lowerBound - Self.marginBeforeS && $0.t <= w.upperBound }.map(\.message)
            } ?? []
            let out = (s.ecg, s.heartRate, events)
            s.ecg.removeAll(keepingCapacity: true)
            s.heartRate.removeAll(keepingCapacity: true)
            s.events.removeAll()
            return out
        }
    }

    public func clearRecorded() {
        state.withLock { s in
            s.ecg.removeAll(keepingCapacity: true)
            s.heartRate.removeAll(keepingCapacity: true)
            s.events.removeAll()
        }
    }

    public func resetLive() {
        ecgLive.reset()
        heartRateLive.reset()
        state.withLock {
            $0.ecgFramesReceived = 0
            $0.heartRatePacketsReceived = 0
            $0.lastECGRange = nil
            $0.history.removeAll()
        }
    }
}
