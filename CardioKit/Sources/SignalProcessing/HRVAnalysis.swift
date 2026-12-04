import CardioCore
import Foundation

/// Species-dependent analysis settings.
///
/// Dogs breathe faster than people, so the high-frequency (respiratory) band reaches higher,
/// and marked respiratory sinus arrhythmia is normal at rest, so a larger beat-to-beat
/// deviation is tolerated before an interval is treated as an artefact.
public struct HRVProfile: Sendable, Equatable {
    public var lfBandHz: ClosedRange<Double>
    public var hfBandHz: ClosedRange<Double>
    /// Where to look for the breathing peak in the R-R spectrum.
    public var respiratoryBandHz: ClosedRange<Double>
    /// Relative deviation from the local median beyond which an interval is an artefact.
    public var artefactThreshold: Double

    public init(lfBandHz: ClosedRange<Double>, hfBandHz: ClosedRange<Double>,
                respiratoryBandHz: ClosedRange<Double>, artefactThreshold: Double) {
        self.lfBandHz = lfBandHz
        self.hfBandHz = hfBandHz
        self.respiratoryBandHz = respiratoryBandHz
        self.artefactThreshold = artefactThreshold
    }

    /// Task Force (1996) short-term bands.
    public static let human = HRVProfile(lfBandHz: 0.04...0.15, hfBandHz: 0.15...0.40,
                                         respiratoryBandHz: 0.10...0.60, artefactThreshold: 0.20)
    /// No validated canine bands exist. HF is extended to 1 Hz (Billman's canine work uses
    /// 0.24–1.04 Hz) so breathing up to 60/min stays inside it. Dogs vary much more from beat
    /// to beat than humans, so the artefact threshold is Kubios' "very low" setting (0.45 s at
    /// 60/min, i.e. 45 % of the local median) rather than the human 20 % rule. See
    /// docs/INTERPRETATION.md.
    public static let dog = HRVProfile(lfBandHz: 0.04...0.15, hfBandHz: 0.15...1.00,
                                       respiratoryBandHz: 0.10...1.00, artefactThreshold: 0.45)
}

// MARK: - Interval classification

public enum RRClass: String, Sendable, Equatable {
    case normal
    /// Short interval followed by a compensatory pause (the pair sums to ~2 local medians).
    case prematureCandidate
    case compensatoryPause
    /// Far from the local median (missed or extra detection, movement).
    case artefact
    /// Physiologically implausible duration.
    case outOfRange
}

public enum RRClassifier {
    public static let minMs = 200.0
    public static let maxMs = 3000.0
    /// Intervals on each side used for the local median.
    public static let neighbourhood = 5
    /// A premature/compensatory pair: each deviates at least this much, in opposite directions.
    public static let prematureThreshold = 0.20
    /// ...and together they last 2 local medians within this tolerance.
    public static let pairSumTolerance = 0.10

    public static func classify(_ rrMs: [Double], artefactThreshold: Double = HRVProfile.human.artefactThreshold) -> [RRClass] {
        let n = rrMs.count
        var out = [RRClass](repeating: .normal, count: n)
        let inRange = rrMs.map { $0 >= minMs && $0 <= maxMs }
        func localMedian(_ i: Int) -> Double? {
            let lo = max(0, i - neighbourhood), hi = min(n - 1, i + neighbourhood)
            let v = (lo...hi).filter { $0 != i && inRange[$0] }.map { rrMs[$0] }
            return v.count >= 3 ? Statistics.median(v) : nil
        }
        var i = 0
        while i < n {
            guard inRange[i] else { out[i] = .outOfRange; i += 1; continue }
            guard let med = localMedian(i) else { i += 1; continue }
            let dev = rrMs[i] / med - 1
            if dev < -prematureThreshold, i + 1 < n, inRange[i + 1],
               rrMs[i + 1] / med - 1 > prematureThreshold,
               abs((rrMs[i] + rrMs[i + 1]) / (2 * med) - 1) <= pairSumTolerance {
                out[i] = .prematureCandidate
                out[i + 1] = .compensatoryPause
                i += 2
                continue
            }
            if abs(dev) > artefactThreshold { out[i] = .artefact }
            i += 1
        }
        return out
    }
}

// MARK: - Metrics

/// Heart rate and variability over a window of R-R intervals. Variability uses only intervals
/// classified `.normal`; successive differences only between adjacent normal intervals.
public struct HRVMetrics: Sendable, Equatable {
    public var intervalCount: Int
    public var acceptedCount: Int
    public var acceptedFraction: Double { intervalCount > 0 ? Double(acceptedCount) / Double(intervalCount) : 0 }
    public var durationS: Double
    public var prematureCandidates: Int
    public var artefacts: Int

    public var meanRRMs: Double
    public var meanHeartRateBPM: Double
    public var minHeartRateBPM: Double
    public var maxHeartRateBPM: Double
    public var sdnnMs: Double
    public var rmssdMs: Double
    /// Fraction (0…1) of successive differences above 50 ms.
    public var pnn50: Double
    /// Coefficient of variation of the intervals, SDNN / mean.
    public var cv: Double
    public var sd1Ms: Double
    public var sd2Ms: Double
    /// ln(variance of the last 20 consecutive normal intervals, ms²); used in canine cardiology.
    public var vasovagalTonusIndex: Double?
    /// Least-squares slope of the instantaneous heart rate, beats/min per minute.
    public var heartRateTrendBPMPerMin: Double?

    public var lfPowerNU: Double?
    public var hfPowerNU: Double?
    public var lfhfRatio: Double?
    /// Breathing rate from the dominant respiratory-band peak of the R-R spectrum, if it is
    /// clearly above chance (Lomb–Scargle false-alarm probability < 1 %).
    public var respiratoryRatePerMin: Double?
    public var spectrum: [SpectrumPoint]
    /// Class of every input interval, in input order.
    public var classes: [RRClass]
}

public struct SpectrumPoint: Sendable, Equatable {
    public var frequencyHz: Double
    /// Normalised Lomb–Scargle power.
    public var power: Double
}

public enum HRVAnalysis {
    public static let minimumAccepted = 5
    public static let minimumSpanForSpectrumS = 30.0
    public static let minimumSpanForTrendS = 30.0
    public static let respiratoryFalseAlarmProbability = 0.01

    /// - Parameters:
    ///   - beatTimes: time (s) of the beat that ends each interval.
    ///   - rrMs: the intervals, oldest first.
    ///   - segments: optional segment id per interval (from `RRBeatReconstruction`); beats may be
    ///     missing between segments, so no successive difference is taken across a change.
    public static func analyze(beatTimes: [Double], rrMs: [Double], segments: [Int]? = nil,
                               profile: HRVProfile) -> HRVMetrics? {
        let n = min(beatTimes.count, rrMs.count)
        guard n > 0 else { return nil }
        let rr = Array(rrMs.prefix(n)), t = Array(beatTimes.prefix(n))
        let seg = segments.map { Array($0.prefix(n)) } ?? Array(repeating: 0, count: n)
        let classes = RRClassifier.classify(rr, artefactThreshold: profile.artefactThreshold)
        let okIdx = classes.indices.filter { classes[$0] == .normal }
        guard okIdx.count >= minimumAccepted else { return nil }
        let ok = okIdx.map { rr[$0] }

        let mean = Statistics.mean(ok)
        let sdnn = sampleSD(ok)
        var diffs = [Double]()
        for k in okIdx.indices.dropFirst() where okIdx[k] == okIdx[k - 1] + 1 && seg[okIdx[k]] == seg[okIdx[k - 1]] {
            diffs.append(rr[okIdx[k]] - rr[okIdx[k - 1]])
        }
        let rmssd = diffs.isEmpty ? 0 : (diffs.reduce(0) { $0 + $1 * $1 } / Double(diffs.count)).squareRoot()
        let pnn50 = diffs.isEmpty ? 0 : Double(diffs.filter { abs($0) > 50 }.count) / Double(diffs.count)
        let sdsd = sampleSD(diffs)
        let sd1 = (0.5 * sdsd * sdsd).squareRoot()
        let sd2 = max(0, 2 * sdnn * sdnn - 0.5 * sdsd * sdsd).squareRoot()

        let okTimes = okIdx.map { t[$0] }
        let span = (okTimes.last ?? 0) - (okTimes.first ?? 0)

        var trend: Double?
        if span >= minimumSpanForTrendS {
            trend = slope(x: okTimes.map { $0 / 60 }, y: ok.map { 60000 / $0 })
        }

        var m = HRVMetrics(
            intervalCount: n, acceptedCount: ok.count, durationS: (t.last ?? 0) - (t.first ?? 0) + rr[0] / 1000,
            prematureCandidates: classes.filter { $0 == .prematureCandidate }.count,
            artefacts: classes.filter { $0 == .artefact || $0 == .outOfRange }.count,
            meanRRMs: mean, meanHeartRateBPM: 60000 / mean,
            minHeartRateBPM: 60000 / ok.max()!, maxHeartRateBPM: 60000 / ok.min()!,
            sdnnMs: sdnn, rmssdMs: rmssd, pnn50: pnn50, cv: mean > 0 ? sdnn / mean : 0,
            sd1Ms: sd1, sd2Ms: sd2, vasovagalTonusIndex: vvti(rr, classes, seg), heartRateTrendBPMPerMin: trend,
            lfPowerNU: nil, hfPowerNU: nil, lfhfRatio: nil, respiratoryRatePerMin: nil, spectrum: [],
            classes: classes)

        if span >= minimumSpanForSpectrumS {
            spectral(times: okTimes, rr: ok, meanRR: mean, profile: profile, into: &m)
        }
        return m
    }

    /// ln(sample variance) of the most recent run of 20 consecutive normal intervals.
    static func vvti(_ rr: [Double], _ classes: [RRClass], _ seg: [Int]) -> Double? {
        var run = [Double]()
        for i in stride(from: rr.count - 1, through: 0, by: -1) {
            if i + 1 < rr.count, seg[i] != seg[i + 1] { run.removeAll() }
            if classes[i] == .normal {
                run.append(rr[i])
                if run.count == 20 { break }
            } else {
                run.removeAll()
            }
        }
        guard run.count == 20 else { return nil }
        let v = sampleSD(run)
        return v > 0 ? log(v * v) : nil
    }

    // MARK: Spectrum

    static func spectral(times: [Double], rr: [Double], meanRR: Double, profile: HRVProfile, into m: inout HRVMetrics) {
        // The beat sequence samples the R-R signal at the heart rate; nothing above half of it
        // can be resolved.
        let nyquist = 0.5 * 1000 / meanRR
        let fMax = min(max(profile.hfBandHz.upperBound, profile.respiratoryBandHz.upperBound), nyquist)
        let df = 0.002
        var freqs = [Double]()
        var f = 0.02
        while f <= fMax {
            freqs.append(f)
            f += df
        }
        guard !freqs.isEmpty else { return }
        let power = lombScargle(times: times, values: rr, frequencies: freqs)
        m.spectrum = zip(freqs, power).map { SpectrumPoint(frequencyHz: $0, power: $1) }

        func bandPower(_ b: ClosedRange<Double>) -> Double {
            zip(freqs, power).filter { b.contains($0.0) }.reduce(0) { $0 + $1.1 } * df
        }
        let lf = bandPower(profile.lfBandHz), hf = bandPower(profile.hfBandHz)
        if lf + hf > 0 {
            m.lfPowerNU = 100 * lf / (lf + hf)
            m.hfPowerNU = 100 * hf / (lf + hf)
            m.lfhfRatio = hf > 0 ? lf / hf : nil
        }

        let band = profile.respiratoryBandHz.lowerBound...min(profile.respiratoryBandHz.upperBound, nyquist)
        let inBand = zip(freqs, power).filter { band.contains($0.0) }
        if let peak = inBand.max(by: { $0.1 < $1.1 }) {
            // Lomb–Scargle false-alarm probability with ~N independent frequencies.
            let fap = 1 - pow(1 - exp(-peak.1), Double(times.count))
            if fap < respiratoryFalseAlarmProbability, peak.0 > band.lowerBound + df, peak.0 < band.upperBound - df {
                m.respiratoryRatePerMin = peak.0 * 60
            }
        }
    }

    /// Normalised Lomb–Scargle periodogram (Press & Rybicki form, power / variance).
    static func lombScargle(times: [Double], values: [Double], frequencies: [Double]) -> [Double] {
        let mean = Statistics.mean(values)
        let y = values.map { $0 - mean }
        let variance = y.reduce(0) { $0 + $1 * $1 } / Double(max(1, y.count - 1))
        guard variance > 0 else { return frequencies.map { _ in 0 } }
        return frequencies.map { f in
            let w = 2 * Double.pi * f
            var s2 = 0.0, c2 = 0.0
            for t in times {
                s2 += sin(2 * w * t)
                c2 += cos(2 * w * t)
            }
            let tau = atan2(s2, c2) / (2 * w)
            var yc = 0.0, ys = 0.0, cc = 0.0, ss = 0.0
            for (t, v) in zip(times, y) {
                let c = cos(w * (t - tau)), s = sin(w * (t - tau))
                yc += v * c
                ys += v * s
                cc += c * c
                ss += s * s
            }
            let p = (cc > 0 ? yc * yc / cc : 0) + (ss > 0 ? ys * ys / ss : 0)
            return p / (2 * variance)
        }
    }

    // MARK: Helpers

    static func sampleSD(_ v: [Double]) -> Double {
        guard v.count > 1 else { return 0 }
        let m = Statistics.mean(v)
        return (v.reduce(0) { $0 + ($1 - m) * ($1 - m) } / Double(v.count - 1)).squareRoot()
    }

    static func slope(x: [Double], y: [Double]) -> Double? {
        guard x.count >= 3 else { return nil }
        let mx = Statistics.mean(x), my = Statistics.mean(y)
        var sxy = 0.0, sxx = 0.0
        for (a, b) in zip(x, y) {
            sxy += (a - mx) * (b - my)
            sxx += (a - mx) * (a - mx)
        }
        return sxx > 0 ? sxy / sxx : nil
    }
}


// MARK: - Live analysis from strap notifications

public struct LiveBeat: Sendable, Equatable {
    public var timeS: Double
    public var rrMs: Double
    public var segment: Int
    public var rrClass: RRClass
    public var heartRateBPM: Double { 60000 / rrMs }
}

public struct LiveHRV: Sendable, Equatable {
    public var metrics: HRVMetrics
    /// The intervals of the window, oldest first.
    public var beats: [LiveBeat]
    /// Median of the heart rate the strap itself reported in the window.
    public var medianReportedBPM: Double?

    public init(metrics: HRVMetrics, beats: [LiveBeat], medianReportedBPM: Double? = nil) {
        self.metrics = metrics
        self.beats = beats
        self.medianReportedBPM = medianReportedBPM
    }

    /// Consecutive intervals differing by more than this factor are physiologically implausible
    /// as a steady pattern: even marked sinus arrhythmia and atrial fibrillation change the
    /// interval more gradually, and a single missed beat gives about 2.
    public static let implausibleJumpRatio = 2.2

    /// Share of consecutive interval pairs (same segment) that jump by more than
    /// `implausibleJumpRatio`, or nil with fewer than 20 pairs.
    public var implausibleJumpFraction: Double? {
        let pairs = zip(beats, beats.dropFirst()).filter { $0.segment == $1.segment }
        guard pairs.count >= 20 else { return nil }
        let jumps = pairs.filter { max($0.rrMs / $1.rrMs, $1.rrMs / $0.rrMs) > Self.implausibleJumpRatio }.count
        return Double(jumps) / Double(pairs.count)
    }
}

extension HRVAnalysis {
    /// Analyses the R-R intervals whose beats fall in the last `windowS` seconds before `now`.
    /// Beat times are rebuilt from all `packets` given (a longer history anchors them better).
    public static func analyze(packets: [StrapHeartRatePacket], windowS: Double, now: Double,
                               profile: HRVProfile) -> LiveHRV? {
        let all = RRBeatReconstruction.reconstruct(packets: packets)
        let inWindow = all.filter { $0.beatUptimeS >= now - windowS && $0.beatUptimeS <= now + 1 }
        guard let m = analyze(beatTimes: inWindow.map(\.beatUptimeS), rrMs: inWindow.map { $0.rrS * 1000 },
                              segments: inWindow.map(\.segment), profile: profile) else { return nil }
        let beats = zip(inWindow, m.classes).map {
            LiveBeat(timeS: $0.beatUptimeS, rrMs: $0.rrS * 1000, segment: $0.segment, rrClass: $1)
        }
        let reported = packets.filter { $0.receivedAt >= now - windowS && $0.receivedAt <= now + 1 }.map { Double($0.bpm) }
        return LiveHRV(metrics: m, beats: beats, medianReportedBPM: reported.isEmpty ? nil : Statistics.median(reported))
    }
}
