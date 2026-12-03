import CardioCore
import Foundation

/// One ECG sample from the strap, with its strap-clock time and mapped uptime.
public struct StrapECGRow: Sendable, Equatable {
    public var sensorTimeNs: Int64
    public var frameIndex: Int
    public var receivedAt: Double
    public var uptimeS: Double
    public var microV: Int32
}

/// One R-R interval, with the estimated uptime of the beat that ended it.
public struct StrapRRRow: Sendable, Equatable {
    public var beatUptimeS: Double
    public var rrS: Double
    public var segment: Int
    public var packetIndex: Int
    public var receivedAt: Double
    public var bpm: Int
    public var sensorContact: SensorContact
}

/// Strap data of one session, mapped onto the uptime clock and trimmed to the recording window.
public struct StrapRecording: Sendable {
    public static let ecgFileName = "polar_ecg.csv"
    public static let rrFileName = "polar_rr.csv"

    public var info: ReferenceStrapInfo
    public var ecgRows: [StrapECGRow]
    public var rrRows: [StrapRRRow]

    /// - Parameters:
    ///   - ecgFrames, heartRatePackets: everything received around the window, in arrival order.
    ///     All ECG frames are used to fit the clock mapping; only samples inside `window` are kept.
    ///   - notes: connection and control-point messages to keep with the data.
    public static func build(deviceName: String, ecgFrames: [StrapECGFrame], heartRatePackets: [StrapHeartRatePacket],
                             window: ClosedRange<Double>, notes: [String],
                             nominalECGRateHz: Double = 130) -> StrapRecording {
        var notes = notes

        // ECG
        var ecgRows = [StrapECGRow]()
        var ecgInfo: StrapECGStreamInfo?
        let mapping = StrapClockMapping.fit(sensorNs: ecgFrames.map(\.sensorTimeNs), receivedAt: ecgFrames.map(\.receivedAt))
        if let mapping {
            let times = ECGTiming.sampleSensorTimesNs(frames: ecgFrames, nominalRateHz: nominalECGRateHz)
            var k = 0
            for (fi, f) in ecgFrames.enumerated() where !f.samplesMicroV.isEmpty {
                for v in f.samplesMicroV {
                    let ns = times[k]
                    k += 1
                    let up = mapping.uptime(forSignedSensorNs: ns)
                    guard window.contains(up) else { continue }
                    ecgRows.append(StrapECGRow(sensorTimeNs: ns, frameIndex: fi, receivedAt: f.receivedAt, uptimeS: up, microV: v))
                }
            }
            var rate: Double?
            if ecgRows.count >= 2, let a = ecgRows.first?.sensorTimeNs, let b = ecgRows.last?.sensorTimeNs, b > a {
                rate = Double(ecgRows.count - 1) / (Double(UInt64(bitPattern: b &- a)) / 1e9)   // no trap on odd timestamps
            }
            let gaps = ECGTiming.gapCount(frames: ecgFrames, nominalRateHz: nominalECGRateHz)
            if gaps > 0 {
                notes.append("\(gaps) gap\(gaps == 1 ? "" : "s") in the ECG stream (lost frames or a reconnect).")
            }
            if mapping.method == .offsetOnly {
                notes.append("Strap clock mapped with an offset only (no drift correction): \(mapping.frameCount) ECG frames over \(String(format: "%.1f", mapping.spanS)) s.")
            }
            ecgInfo = StrapECGStreamInfo(
                fileName: ecgFileName, units: "µV", nominalSampleRateHz: nominalECGRateHz, effectiveSampleRateHz: rate,
                sampleCount: ecgRows.count, frameCount: ecgFrames.count, frameGapCount: gaps, clockMapping: mapping,
                sampleEncoding: "PMD ECG frame type 0, signed 24-bit little-endian µV")
        } else {
            notes.append("No ECG frames were received from the strap during the recording.")
        }

        // R-R intervals
        let beats = RRBeatReconstruction.reconstruct(packets: heartRatePackets)
        let rrRows = beats.compactMap { b -> StrapRRRow? in
            guard window.contains(b.beatUptimeS) else { return nil }
            let p = heartRatePackets[b.packetIndex]
            return StrapRRRow(beatUptimeS: b.beatUptimeS, rrS: b.rrS, segment: b.segment, packetIndex: b.packetIndex,
                              receivedAt: p.receivedAt, bpm: p.bpm, sensorContact: p.sensorContact)
        }
        var rrInfo: StrapRRStreamInfo?
        if !heartRatePackets.isEmpty {
            rrInfo = StrapRRStreamInfo(
                fileName: rrFileName, intervalCount: rrRows.count, packetCount: heartRatePackets.count,
                packetsWithoutContact: heartRatePackets.filter { $0.sensorContact == .notDetected }.count,
                segmentCount: Set(rrRows.map(\.segment)).count,
                beatTimeMethod: "Cumulative R-R sum per segment, anchored so that no beat follows the notification that reported it (lower-envelope; biased late by the shortest beat-to-notification delay).")
        } else {
            notes.append("No heart rate notifications were received from the strap during the recording.")
        }

        return StrapRecording(info: ReferenceStrapInfo(deviceName: deviceName, ecg: ecgInfo, rr: rrInfo, notes: notes),
                              ecgRows: ecgRows, rrRows: rrRows)
    }
}

/// CSV files of the strap streams.
///
/// ```
/// polar_ecg.csv  index,t_rel_s,t_uptime_s,sensor_time_ns,frame_index,received_uptime_s,ecg_uv
/// polar_rr.csv   index,t_rel_s,t_uptime_s,rr_s,segment,packet_index,received_uptime_s,hr_bpm,sensor_contact
/// ```
///
/// * `sensor_time_ns` is the raw strap clock; `t_uptime_s` is derived from it through the clock
///   mapping in metadata.json, so the mapping can be redone offline from `sensor_time_ns`,
///   `frame_index` and `received_uptime_s`.
/// * In `polar_rr.csv`, `t_rel_s`/`t_uptime_s` are the estimated time of the beat that *ended*
///   the interval `rr_s`. The column name lets the file be used directly as
///   `analyze_session.py --reference`.
public enum StrapCSV {
    public static let ecgHeader = "index,t_rel_s,t_uptime_s,sensor_time_ns,frame_index,received_uptime_s,ecg_uv"
    public static let rrHeader = "index,t_rel_s,t_uptime_s,rr_s,segment,packet_index,received_uptime_s,hr_bpm,sensor_contact"

    public static func encodeECG(_ rows: [StrapECGRow], referenceUptimeS: Double) -> String {
        var out = ecgHeader + "\n"
        out.reserveCapacity(rows.count * 72)
        for (i, r) in rows.enumerated() {
            out += String(format: "%d,%.6f,%.6f,%lld,%d,%.6f,%d\n",
                          i, r.uptimeS - referenceUptimeS, r.uptimeS, r.sensorTimeNs, r.frameIndex, r.receivedAt, r.microV)
        }
        return out
    }

    public static func encodeRR(_ rows: [StrapRRRow], referenceUptimeS: Double) -> String {
        var out = rrHeader + "\n"
        for (i, r) in rows.enumerated() {
            out += String(format: "%d,%.6f,%.6f,%.6f,%d,%d,%.6f,%d,%@\n",
                          i, r.beatUptimeS - referenceUptimeS, r.beatUptimeS, r.rrS, r.segment, r.packetIndex,
                          r.receivedAt, r.bpm, r.sensorContact.rawValue as NSString)
        }
        return out
    }
}
