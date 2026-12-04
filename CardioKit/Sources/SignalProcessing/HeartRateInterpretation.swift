import CardioCore
import Foundation

/// Who is wearing the strap; selects reference ranges and analysis bands.
public enum MonitorSubject: String, CaseIterable, Sendable {
    case dogSmall, dogMedium, dogLarge, puppy, human

    public var label: String {
        switch self {
        case .dogSmall: "Dog ≤ 10 kg"
        case .dogMedium: "Dog 10–20 kg"
        case .dogLarge: "Dog > 20 kg"
        case .puppy: "Puppy ≤ 12 months"
        case .human: "Human"
        }
    }

    public var isDog: Bool { self != .human }
    public var profile: HRVProfile { isDog ? .dog : .human }

    /// Typical resting heart rate, beats/min. No authoritative size-specific clinic ranges
    /// exist for dogs, so all dogs share the clinic range (`ReferenceValues`).
    public var restingRangeBPM: ClosedRange<Double> {
        isDog ? ReferenceValues.dogClinicRestingBPM : ReferenceValues.humanRestingBPM
    }

    /// Median heart rate of dogs lying still at home, for this size or age group.
    public var homeRestingMedianBPM: Double? {
        switch self {
        case .dogSmall: 65.0
        case .dogMedium: 62.1
        case .dogLarge: 59.5
        case .puppy: 78.5
        case .human: nil
        }
    }
}

/// One descriptive statement about the current window. Findings describe and give reference
/// values; they never diagnose.
public struct Finding: Sendable, Equatable, Identifiable {
    public enum Level: Int, Sendable, Comparable {
        /// About the measurement itself (contact, gaps, artefacts).
        case quality
        /// Something worth a closer look, or worth discussing with a professional if it persists.
        case attention
        /// Within the usual reference range or a usual pattern.
        case typical
        /// Neutral context.
        case info

        public static func < (a: Level, b: Level) -> Bool { a.rawValue < b.rawValue }
    }

    public var id: String
    public var level: Level
    public var title: String
    public var detail: String
    public var source: String?
}

/// Reference values used by the interpretations, with their sources. Sources were checked on
/// 2026-12-04; see docs/INTERPRETATION.md for the full list with links.
public enum ReferenceValues {
    // Dog heart rate.
    public static let dogClinicRestingBPM: ClosedRange<Double> = 70...120
    public static let dogRestingSource = "Merck Veterinary Manual, resting heart rate table (adult dog 70–120/min). Dogs lying still at home: median ≈ 60/min (≤10 kg 65, ≤20 kg 62, >20 kg 59.5, puppies 78.5; AI-COLLAR study, 703 dogs, 2025)."
    public static let dogHolterSource = "24-h Holter in 60 healthy dogs: median minimum 42, mean 73, maximum 190/min, no relation to body weight (PubMed 20634163)."
    public static let dogExerciseSource = "Agility competition: Holter mean 117/min, peaks ≈ 267/min; stress raises heart rate by 15–50/min (Animals 2024 14:1818; Front Vet Sci 2021)."

    // Human heart rate.
    public static let humanRestingBPM: ClosedRange<Double> = 60...100
    public static let humanRestingSource = "American Heart Association: resting heart rate 60–100/min (Spodick proposed 50–90/min)."
    public static func humanMaxBPM(age: Int) -> Double { 208 - 0.7 * Double(age) }
    public static let humanMaxSource = "HRmax = 208 − 0.7 × age (Tanaka, Monahan & Seals 2001). Intensity: moderate 50–70 %, vigorous 70–85 % of HRmax (American Heart Association, which estimates HRmax as 220 − age)."

    // Breathing.
    public static let dogRestingBreathsUpper = 30.0
    public static let dogBreathingSource = "Sleeping respiratory rate: healthy dogs ≈ 13/min, generally under 30/min (Rishniw 2012); dogs with subclinical heart disease ≈ 16/min (Ohad 2013). ACVIM 2019: a rise above the dog's own baseline is the most useful sign."

    // Rhythm.
    public static let rsaSource = "ACVIM 2019 MMVD consensus: dogs with marked sinus arrhythmia and relatively slow rates are less likely to have clinical signs of heart disease; sinus arrhythmia decreases as mitral valve disease advances (Baisan 2024) and is abolished by atropine."
    public static let dogHRVSource = "Short-term HRV in 79 resting dogs in a clinic: median SDNN 62 ms, RMSSD 57 ms (IQR 33–121), pNN50 28 % (Baisan 2020); other studies report far higher values, so there is no single canine norm."
    public static let humanHRVSource = "Short-term (5 min) norms in adults: SDNN 50 ± 16 ms, RMSSD 42 ± 15 ms (range 19–75), LF/HF 2.8 ± 2.6 (Nunan et al. 2010)."
    public static let spectralSource = "Task Force 1996 bands LF 0.04–0.15, HF 0.15–0.40 Hz (dog HF extended to 1 Hz here to cover faster breathing; no validated canine bands exist). LF/HF does not reliably index sympathovagal balance (Billman 2013, reviewed by Shaffer & Ginsberg 2017)."
    public static let prematureSource = "A premature beat shows in R-R as a short interval followed by a compensatory pause, the pair lasting ≈ 2 normal intervals."
    public static let vvtiSource = "VVTI = ln(variance of 20 consecutive R-R, ms²) (Häggström 1996). It falls as heart rate rises and is higher in brachycephalic breeds (Doxey & Boswood 2004). Healthy French Bulldogs 8.8 ± 1.4 (Trauffler 2019); mitral valve disease B1 8.6, B2 7.3, heart failure (C) 5.6, cut-off ≈ 6.7 (Pesq. Vet. Bras.)."
    public static let vvtiHeartFailureCutoff = 6.7
}

public enum HeartRateInterpretation {
    public static let staleAfterS = 5.0
    public static let minAcceptedFraction = 0.8
    public static let trendThresholdBPMPerMin = 5.0
    /// Above this share of implausible interval jumps the data is treated as no heartbeat signal.
    /// Poor-contact recordings from a real H10 scored 0.53–0.55; regular rhythms, marked sinus
    /// arrhythmia and random atrial-fibrillation-like intervals score 0, and an extreme ±45 %
    /// swing every third beat 0.34.
    public static let unusableJumpFraction = 0.4

    /// Why the window cannot be interpreted at all, or nil. Poor electrode contact makes the
    /// strap report random intervals (and often a steady or zero heart rate) while still
    /// claiming skin contact; interpreting those would be misleading. A genuinely irregular
    /// rhythm is deliberately *not* caught here: it is reported, not hidden.
    public static func unusableReason(_ live: LiveHRV) -> String? {
        if let bpm = live.medianReportedBPM, bpm == 0 {
            return "The strap reports a heart rate of 0: it finds no heartbeat in its ECG."
        }
        if let jumps = live.implausibleJumpFraction, jumps > unusableJumpFraction {
            return String(format: "%.0f %% of consecutive intervals jump by more than a factor of %.1f, which no heart rhythm does this often: the strap is mistaking noise for beats.",
                          100 * jumps, LiveHRV.implausibleJumpRatio)
        }
        return nil
    }

    public static func findings(live: LiveHRV?, latestBPM: Int?, contact: SensorContact?, dataAgeS: Double?,
                                windowS: Double, subject: MonitorSubject, humanAgeYears: Int) -> [Finding] {
        var out = [Finding]()

        // Measurement quality first.
        if contact == .notDetected {
            out.append(Finding(id: "quality.contact", level: .quality, title: "No skin contact",
                               detail: "The strap reports no electrode contact. Moisten the electrodes (or use ECG gel) and part the fur under them; values are unreliable until contact returns.",
                               source: nil))
        }
        if let age = dataAgeS, age > staleAfterS {
            out.append(Finding(id: "quality.stale", level: .quality, title: "No new data",
                               detail: String(format: "Nothing has arrived from the strap for %.0f s. Check that it is worn, in range and connected.", age),
                               source: nil))
        }
        guard let live else {
            if out.isEmpty {
                out.append(Finding(id: "quality.collecting", level: .quality, title: "Collecting",
                                   detail: "Waiting for enough beat-to-beat intervals.", source: nil))
            }
            return out
        }
        if let reason = unusableReason(live) {
            out.append(Finding(id: "quality.noBeats", level: .quality, title: "No reliable heartbeat signal",
                               detail: reason + " This is almost always electrode contact: wet the electrode areas of the strap, tighten it directly on the skin (on a dog, part or clip the fur), and wash the strap if it is old. The strap's own skin-contact flag can stay on even then. Nothing is interpreted until the signal returns.",
                               source: nil))
            return out.sorted { $0.level < $1.level }
        }
        let m = live.metrics
        if m.acceptedFraction < minAcceptedFraction {
            out.append(Finding(id: "quality.artefacts", level: .quality, title: "Many intervals left out",
                               detail: String(format: "Only %.0f %% of the intervals in the window were used. Movement, poor contact or a genuinely irregular rhythm make all measures below less reliable.", m.acceptedFraction * 100),
                               source: nil))
        }
        if m.durationS < 0.8 * windowS {
            out.append(Finding(id: "quality.filling", level: .info, title: "Window still filling",
                               detail: String(format: "%.0f s of %.0f s collected so far.", m.durationS, windowS),
                               source: nil))
        }

        out += rateFindings(m, subject: subject, humanAgeYears: humanAgeYears)
        out += rhythmFindings(m, subject: subject)
        return out.sorted { $0.level < $1.level }
    }

    // MARK: Heart rate level and trend

    static func rateFindings(_ m: HRVMetrics, subject: MonitorSubject, humanAgeYears: Int) -> [Finding] {
        var out = [Finding]()
        let r = subject.restingRangeBPM
        let hr = m.meanHeartRateBPM
        let range = String(format: "%.0f–%.0f/min", r.lowerBound, r.upperBound)
        let home = subject.homeRestingMedianBPM.map { String(format: " Dogs of this group lying still at home: median %.0f/min.", $0) } ?? ""
        if subject.isDog {
            if r.contains(hr) {
                out.append(Finding(id: "rate.inRange", level: .typical, title: "Within the typical resting range",
                                   detail: String(format: "Mean %.0f/min; adult dogs at rest in a clinic: %@.", hr, range) + home,
                                   source: ReferenceValues.dogRestingSource))
            } else if hr > r.upperBound {
                let puppy = subject == .puppy ? " Puppies run faster than adult dogs." : ""
                out.append(Finding(id: "rate.above", level: subject == .puppy ? .info : .attention,
                                   title: "Above the typical resting range",
                                   detail: String(format: "Mean %.0f/min; adult dogs at rest in a clinic: %@.", hr, range) + puppy
                                       + " Expected during activity, excitement, stress, heat or pain (agility: mean ≈ 117/min, peaks over 250/min). If a calm, resting dog is repeatedly this fast, discuss it with a veterinarian.",
                                   source: ReferenceValues.dogExerciseSource))
            } else {
                out.append(Finding(id: "rate.below", level: hr >= 45 ? .info : .attention,
                                   title: "Below the clinic resting range",
                                   detail: String(format: "Mean %.0f/min; clinic range %@.", hr, range) + home
                                       + " Relaxed and sleeping dogs are often this slow (24-h minimum in healthy dogs ≈ 42/min). A slow rate together with weakness, collapse or poor exercise tolerance needs a veterinarian.",
                                   source: ReferenceValues.dogHolterSource))
            }
        } else {
            if r.contains(hr) {
                out.append(Finding(id: "rate.inRange", level: .typical, title: "Within the typical resting range",
                                   detail: String(format: "Mean %.0f/min; adults at rest: %@.", hr, range),
                                   source: ReferenceValues.humanRestingSource))
            } else if hr > r.upperBound {
                out.append(Finding(id: "rate.above", level: .info, title: "Above the resting range",
                                   detail: String(format: "Mean %.0f/min; adults at rest: %@. Expected during activity, stress, caffeine or fever; a resting rate repeatedly above the range is worth discussing with a doctor.", hr, range),
                                   source: ReferenceValues.humanRestingSource))
            } else {
                out.append(Finding(id: "rate.below", level: .info, title: "Below the resting range",
                                   detail: String(format: "Mean %.0f/min; adults at rest: %@. Common in sleep and in fit people; a slow rate with dizziness, fainting or breathlessness needs a doctor.", hr, range),
                                   source: ReferenceValues.humanRestingSource))
            }
            let maxHR = ReferenceValues.humanMaxBPM(age: humanAgeYears)
            let pct = 100 * hr / maxHR
            let zone = switch pct {
            case ..<50: "light (below moderate intensity)"
            case ..<70: "moderate intensity"
            case ..<85: "vigorous intensity"
            default: "near maximal"
            }
            out.append(Finding(id: "human.zone", level: .info, title: "Intensity",
                               detail: String(format: "%.0f %% of the estimated maximum %.0f/min (age %d): %@.", pct, maxHR, humanAgeYears, zone),
                               source: ReferenceValues.humanMaxSource))
        }

        if let trend = m.heartRateTrendBPMPerMin, abs(trend) >= trendThresholdBPMPerMin {
            out.append(Finding(id: trend > 0 ? "rate.rising" : "rate.falling", level: .info,
                               title: trend > 0 ? "Heart rate rising" : "Heart rate falling",
                               detail: String(format: "%+.0f/min per minute over the window.", trend)
                                   + (trend < 0 ? " A steady fall after effort is the normal recovery." : ""),
                               source: nil))
        }
        return out
    }

    // MARK: Rhythm

    static func rhythmFindings(_ m: HRVMetrics, subject: MonitorSubject) -> [Finding] {
        var out = [Finding]()
        if let breaths = m.respiratoryRatePerMin, (m.hfPowerNU ?? 0) >= 50 {
            out.append(Finding(id: "rhythm.rsa", level: .typical, title: "Heart rate follows breathing",
                               detail: String(format: "The intervals rise and fall about %.0f times a minute, which is the breathing rate. This respiratory sinus arrhythmia reflects vagal (parasympathetic) tone and is a normal finding at rest%@.", breaths,
                                              subject.isDog ? "; in dogs it is often very marked, and marked sinus arrhythmia with a slow rate goes with fewer signs of heart disease" : "")
                                   + String(format: " Breathing faster than half the heart rate (here %.0f/min), such as panting, cannot be measured this way and can show up as a false, slower rate.", m.meanHeartRateBPM / 2),
                               source: subject.isDog ? ReferenceValues.rsaSource : ReferenceValues.spectralSource))
            if subject.isDog, breaths > ReferenceValues.dogRestingBreathsUpper {
                out.append(Finding(id: "resp.dogFast", level: .attention, title: "Fast breathing estimate",
                                   detail: String(format: "About %.0f breaths/min estimated from the heart rhythm. Healthy dogs breathe about 13/min in sleep and generally under %.0f/min at rest; for a dog with heart disease, a rise above its own sleeping baseline is a reason to contact the veterinarian. Only meaningful asleep or fully at rest: awake, sniffing or warm dogs breathe faster, and panting cannot be measured this way.", breaths, ReferenceValues.dogRestingBreathsUpper),
                                   source: ReferenceValues.dogBreathingSource))
            }
        } else if subject.isDog, m.rmssdMs < 20, m.acceptedFraction >= minAcceptedFraction {
            out.append(Finding(id: "rhythm.lowVariability", level: .info, title: "Little beat-to-beat variation",
                               detail: String(format: "RMSSD %.0f ms with no breathing-linked variation (resting dogs in a clinic study: median 57 ms). Usual during activity, excitement or stress. Sinus arrhythmia decreases as heart disease advances, so its persistent absence in a fully resting dog with heart disease is worth mentioning to the veterinarian.", m.rmssdMs),
                               source: ReferenceValues.rsaSource))
        }

        if subject.isDog {
            out.append(Finding(id: "hrv.dog", level: .info, title: "Variability",
                               detail: String(format: "RMSSD %.0f ms, SDNN %.0f ms. Reported values in healthy dogs vary several-fold between studies; compare the same dog at rest over time rather than against a single norm.", m.rmssdMs, m.sdnnMs),
                               source: ReferenceValues.dogHRVSource))
        } else {
            let where_ = m.rmssdMs < 19 ? "below" : (m.rmssdMs > 75 ? "above" : "within")
            out.append(Finding(id: "hrv.human", level: .info, title: "Variability",
                               detail: String(format: "RMSSD %.0f ms, %@ the range of adult short-term norms (19–75 ms, mean 42). Variability falls with age, effort, stress and poor sleep, and rises with fitness and rest.", m.rmssdMs, where_),
                               source: ReferenceValues.humanHRVSource))
        }

        if m.prematureCandidates > 0 {
            out.append(Finding(id: "rhythm.premature", level: .attention, title: "Short–long interval pairs",
                               detail: "\(m.prematureCandidates) time(s) a short interval was followed by a compensatory pause, the R-R pattern of a premature beat. It can also be a detection error (movement, poor contact): check the ECG trace. Occasional premature beats occur in healthy individuals; frequent ones are worth an ECG by a professional.",
                               source: ReferenceValues.prematureSource))
        }

        if let vvti = m.vasovagalTonusIndex, subject.isDog {
            let low = vvti < ReferenceValues.vvtiHeartFailureCutoff
            // A fast rate lowers VVTI by itself, so a low value is only raised at a resting rate.
            let resting = m.meanHeartRateBPM <= subject.restingRangeBPM.upperBound
            out.append(Finding(id: "rhythm.vvti", level: low && resting ? .attention : .info, title: "Vasovagal tonus index",
                               detail: String(format: "VVTI %.1f (last 20 intervals). ", vvti)
                                   + (low && !resting ? "Low, as expected at this heart rate: activity and excitement lower it. It is only meaningful for a calm, resting dog."
                                      : low ? "Values this low are reported in dogs with heart failure, but excitement and a high heart rate lower it as well; it is only meaningful for a calm, resting dog."
                                          : "Higher values mean more vagal tone. Healthy French Bulldogs averaged 8.8 and dogs with early, silent mitral valve disease 8.6; no reference for healthy dogs of other breeds was found."),
                               source: ReferenceValues.vvtiSource))
        }

        if let lf = m.lfPowerNU, let hf = m.hfPowerNU, m.durationS >= 0.95 * 120 {
            out.append(Finding(id: "rhythm.lfhf", level: .info, title: "Spectral balance",
                               detail: String(format: "LF %.0f n.u., HF %.0f n.u. HF follows breathing-linked vagal activity; LF mixes both branches of the autonomic nervous system, so LF/HF is not a clean \"stress\" index.", lf, hf),
                               source: ReferenceValues.spectralSource))
        }
        return out
    }
}
