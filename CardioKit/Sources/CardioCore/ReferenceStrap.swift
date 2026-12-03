import Foundation

/// Data received from an ECG chest strap (Polar H10) used as a reference for the phone's
/// mechanical beat candidates. The strap has its own clock: its sample times are *not* on the
/// uptime clock and are mapped onto it afterwards (see `StrapClockMapping`).

/// Sensor-contact bits of the Bluetooth Heart Rate Measurement characteristic.
public enum SensorContact: String, Codable, Sendable {
    case notSupported, notDetected, detected
}

/// One Heart Rate Measurement notification (about once per second).
public struct StrapHeartRatePacket: Sendable, Equatable {
    /// Uptime when the app received the notification.
    public var receivedAt: Double
    public var bpm: Int
    public var sensorContact: SensorContact
    /// Beat-to-beat (R-R) intervals completed since the previous notification, oldest first.
    public var rrIntervalsS: [Double]

    public init(receivedAt: Double, bpm: Int, sensorContact: SensorContact, rrIntervalsS: [Double]) {
        self.receivedAt = receivedAt
        self.bpm = bpm
        self.sensorContact = sensorContact
        self.rrIntervalsS = rrIntervalsS
    }
}

/// One raw ECG data frame from the strap.
public struct StrapECGFrame: Sendable, Equatable {
    /// Strap clock timestamp of the **last** sample in the frame, nanoseconds (Polar epoch;
    /// only differences are used).
    public var sensorTimeNs: UInt64
    /// Uptime when the app received the frame.
    public var receivedAt: Double
    public var samplesMicroV: [Int32]

    public init(sensorTimeNs: UInt64, receivedAt: Double, samplesMicroV: [Int32]) {
        self.sensorTimeNs = sensorTimeNs
        self.receivedAt = receivedAt
        self.samplesMicroV = samplesMicroV
    }
}

// MARK: - ECG sample times on the strap clock

public enum ECGTiming {
    /// Spacing implied by consecutive frames may deviate this much from nominal (clock
    /// differences are tiny); beyond it, frames are missing or the clock jumped.
    public static let spacingTolerance = 0.2

    /// Strap-clock time (ns) of every sample, frames in arrival order, as polar-ble-sdk assigns
    /// them: a frame's timestamp is its last sample; earlier samples are spread evenly back to the
    /// previous frame's timestamp. The nominal rate is used instead for the first frame and
    /// whenever that spacing is implausible (a gap from lost frames or a reconnect, or a
    /// timestamp that did not increase), so a gap is never smeared across one frame's samples.
    public static func sampleSensorTimesNs(frames: [StrapECGFrame], nominalRateHz: Double) -> [Int64] {
        var out = [Int64]()
        out.reserveCapacity(frames.reduce(0) { $0 + $1.samplesMicroV.count })
        var previous: Int64?
        for f in frames {
            let n = f.samplesMicroV.count
            guard n > 0 else { continue }
            let ts = Int64(bitPattern: f.sensorTimeNs)
            if let p = previous, let delta = plausibleSpacingNs(from: p, to: ts, samples: n, nominalRateHz: nominalRateHz) {
                for i in 1...n { out.append(i == n ? ts : p &+ Int64((delta * Double(i)).rounded())) }
            } else {
                let delta = 1e9 / nominalRateHz
                for i in 0..<n { out.append(ts &- Int64((delta * Double(n - 1 - i)).rounded())) }
            }
            previous = ts
        }
        return out
    }

    /// Number of places where consecutive frames are further apart than their samples cover.
    public static func gapCount(frames: [StrapECGFrame], nominalRateHz: Double) -> Int {
        var count = 0
        var previous: Int64?
        for f in frames where !f.samplesMicroV.isEmpty {
            let ts = Int64(bitPattern: f.sensorTimeNs)
            if let p = previous, ts > p,
               distanceNs(from: p, to: ts) / Double(f.samplesMicroV.count) > (1e9 / nominalRateHz) * (1 + spacingTolerance) {
                count += 1
            }
            previous = ts
        }
        return count
    }

    /// `ts − p` for `ts > p` without overflow: timestamps come from a Bluetooth device and may
    /// be arbitrary, and a trap here would crash the app while saving a recording.
    private static func distanceNs(from p: Int64, to ts: Int64) -> Double {
        Double(UInt64(bitPattern: ts &- p))
    }

    private static func plausibleSpacingNs(from p: Int64, to ts: Int64, samples n: Int, nominalRateHz: Double) -> Double? {
        guard ts > p else { return nil }
        let delta = distanceNs(from: p, to: ts) / Double(n)
        let ratio = delta / (1e9 / nominalRateHz)
        return abs(ratio - 1) <= spacingTolerance ? delta : nil
    }
}

// MARK: - Strap clock → uptime

/// Maps strap-clock nanoseconds onto the uptime clock:
/// `uptime = uptimeAtReferenceS + slope · (sensorNs − sensorReferenceNs) / 1e9`.
///
/// Fitted from (frame timestamp, receive uptime) pairs. Delivery latency is never negative, so
/// the line is placed along the *lower envelope* of the points (the frames that arrived fastest)
/// rather than through their middle. The minimum radio/stack latency itself cannot be observed
/// this way and remains in the mapped times (a few ms to tens of ms; see SYNCHRONIZATION.md).
public struct StrapClockMapping: Codable, Sendable, Equatable {
    public enum Method: String, Codable, Sendable {
        /// Line below all points minimising the summed latency (an edge of the lower convex hull).
        case linearLowerEnvelope
        /// Slope fixed at 1 (too few frames, too short, or an implausible slope).
        case offsetOnly
    }

    public var method: Method
    public var sensorReferenceNs: UInt64
    public var uptimeAtReferenceS: Double
    /// Uptime seconds per strap second.
    public var slope: Double
    public var driftPPM: Double
    public var frameCount: Int
    public var spanS: Double
    /// Median of (receive uptime − mapped frame time): latency above the fastest frames.
    public var medianDeliveryLatencyS: Double

    public func uptime(forSensorNs ns: UInt64) -> Double {
        uptime(forSignedSensorNs: Int64(bitPattern: ns))
    }

    /// Same, for the `Int64` sample times from `ECGTiming`.
    public func uptime(forSignedSensorNs ns: Int64) -> Double {
        uptimeAtReferenceS + slope * Double(ns &- Int64(bitPattern: sensorReferenceNs)) / 1e9
    }

    public static let minimumSpanForSlopeS = 10.0
    public static let maximumPlausibleDriftPPM = 1000.0

    public static func fit(sensorNs: [UInt64], receivedAt: [Double]) -> StrapClockMapping? {
        let n = min(sensorNs.count, receivedAt.count)
        guard n > 0 else { return nil }
        let ref = sensorNs[0]
        let x = (0..<n).map { Double(Int64(bitPattern: sensorNs[$0] &- ref)) / 1e9 }
        let y = Array(receivedAt.prefix(n))
        let span = (x.max() ?? 0) - (x.min() ?? 0)

        var method = Method.offsetOnly
        var slope = 1.0
        if n >= 5, span >= minimumSpanForSlopeS, let s = lowerEnvelopeSlope(x, y),
           abs(s - 1) * 1e6 <= maximumPlausibleDriftPPM {
            method = .linearLowerEnvelope
            slope = s
        }
        let intercept = zip(x, y).map { $1 - slope * $0 }.min()!
        let residuals = zip(x, y).map { $1 - (intercept + slope * $0) }
        return StrapClockMapping(method: method, sensorReferenceNs: ref, uptimeAtReferenceS: intercept,
                                 slope: slope, driftPPM: (slope - 1) * 1e6, frameCount: n, spanS: span,
                                 medianDeliveryLatencyS: Statistics.median(residuals))
    }

    /// Slope of the lower-convex-hull edge whose line has the smallest summed distance to all
    /// points (all points lie on or above it).
    static func lowerEnvelopeSlope(_ x: [Double], _ y: [Double]) -> Double? {
        let pts = zip(x, y).sorted { ($0.0, $0.1) < ($1.0, $1.1) }
        var hull = [(Double, Double)]()
        for p in pts {
            while hull.count >= 2 {
                let a = hull[hull.count - 2], b = hull[hull.count - 1]
                let cross = (b.0 - a.0) * (p.1 - a.1) - (b.1 - a.1) * (p.0 - a.0)
                if cross <= 0 { hull.removeLast() } else { break }
            }
            hull.append(p)
        }
        let sumX = x.reduce(0, +), sumY = y.reduce(0, +), n = Double(x.count)
        var best: (cost: Double, slope: Double)?
        for i in hull.indices.dropLast() {
            let a = hull[i], b = hull[i + 1]
            guard b.0 > a.0 else { continue }
            let s = (b.1 - a.1) / (b.0 - a.0)
            let c = a.1 - s * a.0
            let cost = sumY - s * sumX - n * c
            if best == nil || cost < best!.cost { best = (cost, s) }
        }
        return best?.slope
    }
}

// MARK: - Beat times from R-R intervals

/// One R-R interval with an estimated uptime for the beat that ended it.
public struct RRBeat: Sendable, Equatable {
    public var packetIndex: Int
    public var rrS: Double
    /// Segments restart the cumulative sum after a gap in the interval stream.
    public var segment: Int
    public var beatUptimeS: Double
}

/// Rebuilds absolute beat times from R-R intervals, which carry no timestamps of their own.
///
/// Within a segment, beat times are the cumulative sum of the intervals plus one anchor. Each
/// beat must have happened before the notification that reported it was received, so the anchor
/// is the latest value that satisfies that for every notification. Beat times are therefore
/// biased late by the shortest beat-to-notification delay in the segment (usually tens of ms)
/// and are less precise than ECG R-peak times. A lost notification that goes undetected shifts
/// every later beat in its segment by the lost intervals.
public enum RRBeatReconstruction {
    /// A new segment starts when the receive-time gap between two interval-carrying
    /// notifications exceeds the intervals the later one reports by more than this.
    public static let maxUnexplainedGapS = 2.5

    public static func reconstruct(packets: [StrapHeartRatePacket]) -> [RRBeat] {
        var out = [RRBeat]()
        var segmentStart = 0
        var cumulative = 0.0
        var anchor = Double.infinity
        var lastReceived: Double?
        var segment = 0

        func closeSegment() {
            for i in segmentStart..<out.count { out[i].beatUptimeS += anchor }
            segmentStart = out.count
            cumulative = 0
            anchor = .infinity
        }

        for (pi, p) in packets.enumerated() where !p.rrIntervalsS.isEmpty {
            let reported = p.rrIntervalsS.reduce(0, +)
            if let last = lastReceived, p.receivedAt - last - reported > maxUnexplainedGapS {
                closeSegment()
                segment += 1
            }
            for rr in p.rrIntervalsS {
                cumulative += rr
                out.append(RRBeat(packetIndex: pi, rrS: rr, segment: segment, beatUptimeS: cumulative))
            }
            anchor = min(anchor, p.receivedAt - cumulative)
            lastReceived = p.receivedAt
        }
        if segmentStart < out.count { closeSegment() }
        return out
    }
}
