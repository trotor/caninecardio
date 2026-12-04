import Acquisition
import CardioCore
import Charts
import SignalProcessing
import SwiftUI

/// Live heart rate and rhythm analysis from the Polar H10, without recording anything.
///
/// The strap's R-R intervals of the last 15 minutes are kept in memory (`StrapCapture`), and
/// the selected window is analysed once a second. Nothing is written to disk.
struct MonitorView: View {
    @Environment(AppModel.self) private var model
    @AppStorage("monitor.subject") private var subjectRaw = MonitorSubject.dogMedium.rawValue
    @AppStorage("monitor.windowS") private var windowS = 120.0
    @AppStorage("monitor.humanAge") private var humanAge = 40

    private static let windowOptions: [Double] = [60, 120, 300, 600]

    private var subject: MonitorSubject { MonitorSubject(rawValue: subjectRaw) ?? .dogMedium }

    var body: some View {
        let session = model.session
        ScrollViewReader { proxy in
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                StrapConnectionRow(session: session)
                settings
                if session.strapEnabled {
                    TimelineView(.periodic(from: .now, by: 1)) { context in
                        MonitorContent(session: session, scroll: proxy, subject: subject, windowS: windowS,
                                       humanAge: humanAge, tick: context.date)
                    }
                } else {
                    Text("Connect a Polar H10 to follow heart rate, rhythm variability and possible respiratory modulation live. Nothing is recorded here; use the Record tab to save a session.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                Text("Experimental research software, not a medical or veterinary device. The interpretations below are general reference values from the literature, not a diagnosis. If you are worried about an animal's or a person's health, contact a veterinarian or a doctor.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 24)
        }
        }
        .navigationTitle("Monitor")
        .onAppear {
            if DebugLaunchOptions.demoStrap && !session.strapEnabled { session.connectStrap() }
        }
    }

    private var settings: some View {
        VStack(alignment: .leading, spacing: 8) {
            LabeledContent("Subject") {
                Picker("Subject", selection: $subjectRaw) {
                    ForEach(MonitorSubject.allCases, id: \.rawValue) { Text($0.label).tag($0.rawValue) }
                }
            }
            if subject == .human {
                Stepper("Age \(humanAge) years", value: $humanAge, in: 10...90)
            }
            LabeledContent("Window") {
                Picker("Window", selection: $windowS) {
                    ForEach(Self.windowOptions, id: \.self) { Text("\(Int($0 / 60)) min").tag($0) }
                }
                .pickerStyle(.segmented)
                .frame(maxWidth: 240)
            }
        }
        .font(.callout)
    }
}

/// Recomputed once a second from the in-memory history.
private struct MonitorContent: View {
    let session: MeasurementSession
    var scroll: ScrollViewProxy?
    let subject: MonitorSubject
    let windowS: Double
    let humanAge: Int
    let tick: Date

    var body: some View {
        let now = ProcessInfo.processInfo.systemUptime
        let history = session.strapCapture.heartRateHistory()
        let latest = history.last
        let live = HRVAnalysis.analyze(packets: history, windowS: windowS, now: now, profile: subject.profile)
        let findings = HeartRateInterpretation.findings(
            live: live, latestBPM: latest.map(\.bpm), contact: latest?.sensorContact,
            dataAgeS: latest.map { now - $0.receivedAt }, windowS: windowS, subject: subject, humanAgeYears: humanAge)

        VStack(alignment: .leading, spacing: 14) {
            header(latest: latest, live: live, now: now)
                .onAppear { debugScroll() }
            LiveECGStrip(session: session)
            if let live, HeartRateInterpretation.unusableReason(live) != nil {
                section("Interpretation") { FindingsList(findings: findings) }.id("findings")
                section("Heart rate, beat by beat") { Tachogram(beats: live.beats, now: now, windowS: windowS) }
                Text("Rhythm metrics, Poincaré plot and spectrum are hidden until the strap detects beats reliably.")
                    .font(.footnote).foregroundStyle(.secondary)
            } else if let live {
                section("Heart rate, beat by beat") { Tachogram(beats: live.beats, now: now, windowS: windowS) }
                section("Rhythm metrics (\(Int(windowS / 60)) min window)") { MetricsGrid(m: live.metrics) }.id("metrics")
                section("Interpretation") { FindingsList(findings: findings) }.id("findings")
                section("Poincaré plot") { PoincarePlot(beats: live.beats) }.id("poincare")
                if !live.metrics.spectrum.isEmpty {
                    section("R-R spectrum") { SpectrumChart(metrics: live.metrics, profile: subject.profile) }.id("spectrum")
                }
            } else {
                FindingsList(findings: findings)
                Text("Collecting intervals… The analysis starts after a few beats; frequency measures need 30 s.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
    }

    private func header(latest: StrapHeartRatePacket?, live: LiveHRV?, now: Double) -> some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Heart rate (strap)").font(.caption).foregroundStyle(.secondary)
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text(latest.map { "\($0.bpm)" } ?? "–").font(.system(size: 48, weight: .semibold, design: .rounded)).monospacedDigit()
                    Text("/min").foregroundStyle(.secondary)
                }
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 4) {
                if let status = session.strapStatus {
                    Text(status.displayText).font(.caption).foregroundStyle(status.displayColor).multilineTextAlignment(.trailing)
                }
                switch latest?.sensorContact {
                case .detected?: Label("Skin contact", systemImage: "checkmark.circle").font(.caption).foregroundStyle(.green)
                case .notDetected?: Label("No skin contact", systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.orange)
                default: EmptyView()
                }
                if let live, HeartRateInterpretation.unusableReason(live) != nil {
                    Label("No reliable beats", systemImage: "exclamationmark.triangle.fill").font(.caption).foregroundStyle(.red)
                } else if let m = live?.metrics {
                    Text(String(format: "window mean %.0f/min", m.meanHeartRateBPM)).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    /// DEBUG-only: `-CCScrollTo metrics|findings|poincare|spectrum` for Simulator screenshots.
    private func debugScroll() {
        #if DEBUG
        if let target = UserDefaults.standard.string(forKey: "CCScrollTo"), let scroll {
            Task {
                try? await Task.sleep(for: .milliseconds(1500))
                scroll.scrollTo(target, anchor: .top)
            }
        }
        #endif
    }

    private func section<C: View>(_ title: String, @ViewBuilder content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.headline)
            content()
        }
    }
}

// MARK: - Live ECG

private struct LiveECGStrip: View {
    let session: MeasurementSession
    private static let windowS = 5.0

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1.0 / 15)) { _ in
            let now = ProcessInfo.processInfo.systemUptime
            let ecg = session.strapCapture.ecgLive.snapshot(since: now - Self.windowS).decimated(buckets: 300).meanRemoved()
            VStack(alignment: .leading, spacing: 4) {
                Text("ECG (Polar H10, mean removed)").font(.caption).foregroundStyle(.secondary)
                WaveformView(times: ecg.times,
                             series: ecg.channels.isEmpty ? [] : [.init(values: ecg.channels[0], color: .pink)],
                             windowEnd: now, windowS: Self.windowS, minHalfRange: 200, unit: "mV", labelScale: 0.001, symmetric: true)
                    .frame(height: 110)
            }
        }
    }
}

// MARK: - Charts

private struct Tachogram: View {
    let beats: [LiveBeat]
    let now: Double
    let windowS: Double

    var body: some View {
        Chart {
            ForEach(Array(beats.enumerated()), id: \.offset) { _, b in
                if b.rrClass == .normal {
                    LineMark(x: .value("s", b.timeS - now), y: .value("/min", b.heartRateBPM),
                             series: .value("segment", b.segment))
                        .foregroundStyle(.red)
                        .lineStyle(StrokeStyle(lineWidth: 1.2))
                } else {
                    PointMark(x: .value("s", b.timeS - now), y: .value("/min", b.heartRateBPM))
                        .foregroundStyle(.orange)
                        .symbolSize(25)
                }
            }
        }
        .chartXScale(domain: -windowS...0)
        .chartYScale(domain: .automatic(includesZero: false))
        .chartXAxisLabel("seconds ago")
        .chartYAxisLabel("beats/min")
        .frame(height: 170)
        Text("Each point is one beat-to-beat interval. Orange: intervals left out of the variability measures (possible premature beat, missed beat or movement).")
            .font(.caption2).foregroundStyle(.secondary)
    }
}

private struct PoincarePlot: View {
    let beats: [LiveBeat]

    var body: some View {
        let pairs = zip(beats, beats.dropFirst()).filter { $0.rrClass == .normal && $1.rrClass == .normal && $0.segment == $1.segment }
        let values = pairs.flatMap { [$0.rrMs, $1.rrMs] }
        let lo = (values.min() ?? 400) - 50, hi = (values.max() ?? 1200) + 50
        Chart {
            ForEach(Array(pairs.enumerated()), id: \.offset) { _, p in
                PointMark(x: .value("RRₙ (ms)", p.0.rrMs), y: .value("RRₙ₊₁ (ms)", p.1.rrMs))
                    .symbolSize(12)
                    .foregroundStyle(.red.opacity(0.6))
            }
            LineMark(x: .value("RRₙ (ms)", lo), y: .value("RRₙ₊₁ (ms)", lo), series: .value("line", "identity"))
                .foregroundStyle(.gray.opacity(0.5))
            LineMark(x: .value("RRₙ (ms)", hi), y: .value("RRₙ₊₁ (ms)", hi), series: .value("line", "identity"))
                .foregroundStyle(.gray.opacity(0.5))
        }
        .chartXScale(domain: lo...hi)
        .chartYScale(domain: lo...hi)
        .chartXAxisLabel("RRₙ (ms)")
        .chartYAxisLabel("RRₙ₊₁ (ms)")
        .aspectRatio(1, contentMode: .fit)
        .frame(maxWidth: 320)
        Text("Each interval against the next. Spread across the diagonal (SD1) reflects fast beat-to-beat variation; spread along it (SD2) slower changes.")
            .font(.caption2).foregroundStyle(.secondary)
    }
}

private struct SpectrumChart: View {
    let metrics: HRVMetrics
    let profile: HRVProfile

    var body: some View {
        let maxP = metrics.spectrum.map(\.power).max() ?? 1
        Chart {
            RectangleMark(xStart: .value("Hz", profile.lfBandHz.lowerBound), xEnd: .value("Hz", profile.lfBandHz.upperBound),
                          yStart: .value("power", 0), yEnd: .value("power", maxP))
                .foregroundStyle(.blue.opacity(0.08))
            RectangleMark(xStart: .value("Hz", profile.hfBandHz.lowerBound),
                          xEnd: .value("Hz", min(profile.hfBandHz.upperBound, metrics.spectrum.last?.frequencyHz ?? 1)),
                          yStart: .value("power", 0), yEnd: .value("power", maxP))
                .foregroundStyle(.green.opacity(0.08))
            ForEach(Array(metrics.spectrum.enumerated()), id: \.offset) { _, p in
                LineMark(x: .value("Hz", p.frequencyHz), y: .value("power", p.power))
                    .foregroundStyle(.primary)
                    .lineStyle(StrokeStyle(lineWidth: 1))
            }
            if let r = metrics.respiratoryRatePerMin {
                RuleMark(x: .value("Hz", r / 60))
                    .foregroundStyle(.green)
                    .annotation(position: .top, alignment: .leading) {
                        Text(String(format: "%.0f/min", r)).font(.caption2).foregroundStyle(.green)
                    }
            }
        }
        .chartXAxisLabel("Hz (× 60 = per minute)")
        .chartYAxis(.hidden)
        .frame(height: 150)
        Text("Lomb–Scargle spectrum of the intervals. Blue band LF, green band HF; a clear HF peak follows breathing (respiratory sinus arrhythmia).")
            .font(.caption2).foregroundStyle(.secondary)
    }
}

// MARK: - Metrics and findings

private struct MetricsGrid: View {
    let m: HRVMetrics

    var body: some View {
        Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 5) {
            row("Mean / min / max", String(format: "%.0f / %.0f / %.0f per min", m.meanHeartRateBPM, m.minHeartRateBPM, m.maxHeartRateBPM))
            row("Trend", m.heartRateTrendBPMPerMin.map { String(format: "%+.1f per min each minute", $0) } ?? "–")
            row("Mean R-R", String(format: "%.0f ms", m.meanRRMs))
            row("SDNN", String(format: "%.0f ms", m.sdnnMs))
            row("RMSSD", String(format: "%.0f ms", m.rmssdMs))
            row("pNN50", String(format: "%.0f %%", m.pnn50 * 100))
            row("CV of R-R", String(format: "%.1f %%", m.cv * 100))
            row("SD1 / SD2", String(format: "%.0f / %.0f ms (ratio %.2f)", m.sd1Ms, m.sd2Ms, m.sd2Ms > 0 ? m.sd1Ms / m.sd2Ms : 0))
            row("VVTI", m.vasovagalTonusIndex.map { String(format: "%.2f", $0) } ?? "– (needs 20 clean intervals)")
            row("LF / HF", m.lfPowerNU.flatMap { lf in m.hfPowerNU.map { String(format: "%.0f / %.0f n.u.", lf, $0) } } ?? "–")
            row("Breathing (from R-R)", m.respiratoryRatePerMin.map { String(format: "%.0f per min", $0) } ?? "no clear peak")
            row("Intervals", "\(m.acceptedCount) of \(m.intervalCount) used"
                + (m.prematureCandidates > 0 ? ", \(m.prematureCandidates) short–long pair(s)" : "")
                + (m.artefacts > 0 ? ", \(m.artefacts) artefact(s)" : ""))
        }
        .font(.callout)
    }

    private func row(_ name: String, _ value: String) -> some View {
        GridRow {
            Text(name).foregroundStyle(.secondary)
            Text(value).monospacedDigit()
        }
    }
}

private struct FindingsList: View {
    let findings: [Finding]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(findings) { f in
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: f.level.symbol).foregroundStyle(f.level.color).frame(width: 20)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(f.title).font(.callout.weight(.semibold))
                        Text(f.detail).font(.footnote)
                        if let source = f.source {
                            Text(source).font(.caption2).foregroundStyle(.secondary)
                        }
                    }
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(f.level.color.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
            }
        }
    }
}

private extension Finding.Level {
    var symbol: String {
        switch self {
        case .quality: "antenna.radiowaves.left.and.right"
        case .typical: "checkmark.circle"
        case .info: "info.circle"
        case .attention: "exclamationmark.circle"
        }
    }

    var color: Color {
        switch self {
        case .quality: .gray
        case .typical: .green
        case .info: .blue
        case .attention: .orange
        }
    }
}
