# Heart-rate interpretations in the Monitor tab

The Monitor tab shows the Polar H10's heart rate, R-R intervals and ECG live, without saving anything. It analyses a sliding window of R-R intervals (1, 2, 5 or 10 min) and lists short written interpretations under the numbers.

The interpretations **describe** the data against published reference values. They are **not a diagnosis**. Most reference values for dogs come from small studies, from clinic recordings, or from a single breed. Where nothing citable was found, the gap is listed here rather than filled with a guess.

Code: `HRVAnalysis.swift` (metrics), `HeartRateInterpretation.swift` (findings, `ReferenceValues`), `CanineCardio/Monitor/MonitorView.swift` (UI). Sources were checked on 2026-12-04.

## What is computed

| Measure | Method |
|---|---|
| Mean heart rate, min, max | From accepted R-R intervals in the window |
| SDNN, RMSSD, pNN50, CV | Standard time-domain definitions over accepted, consecutive intervals |
| Poincaré SD1, SD2 | SD1 = SDSD/√2, SD2 = √(2·SDNN² − ½·SDSD²) (Brennan 2001, PhysioNet implementation) |
| LF, HF (n.u.), LF/HF | Lomb–Scargle periodogram of the R-R series (handles uneven beat times and gaps) |
| Breathing rate | Frequency of the HF peak, reported only if the peak's false-alarm probability is < 0.01 |
| VVTI | ln(sample variance of the last 20 consecutive normal R-R, ms²) |
| Trend | Least-squares slope of heart rate over the window, /min per minute |
| Interval classes | See *Beat classification* |

### Bands

- **Human:** Task Force 1996 bands, LF 0.04–0.15 Hz and HF 0.15–0.40 Hz.
- **Dog:** LF is the same; HF is extended to 1.0 Hz so breathing up to 60/min stays in band.
  - No validated canine bands exist. Billman's canine work uses HF 0.24–1.04 Hz.
  - A 0.40 Hz HF limit would cap detectable breathing at 24/min.

LF/HF is reported only when the window holds about 2 min of beats (≥ 114 s), because LF needs ≥ 2 min of data.

**Aliasing:** the beat sequence samples breathing once per beat, so breathing faster than half the heart rate cannot be resolved. The search stops at that limit, but faster breathing (such as panting) folds back and can appear as a false, slower rate. The RSA finding says so.

### Beat classification

Each interval is compared with the median of up to 5 accepted neighbours on each side.

| Class | Rule |
|---|---|
| **Out of range** | < 200 ms or > 3000 ms |
| **Premature candidate + compensatory pause** | ≥ 20 % shorter than the local median, followed by one ≥ 20 % longer, the pair summing to 2 × median ± 10 % |
| **Artefact** | Deviates from the local median by more than the profile threshold |
| **Normal** | Everything else |

Artefact thresholds:

- **Human:** 20 % (Malik rule).
- **Dog:** 45 %, the same as Kubios' "very low" threshold (0.45 s at 60/min).
  - Dogs vary far more from beat to beat than humans, so the human 20 % rule would remove normal respiratory sinus arrhythmia.
  - Known limitation: a premature beat that is less than 45 % early and has no clean compensatory pause counts as normal in a dog.

Only normal intervals go into the metrics. Premature and compensatory intervals are counted separately.

## Findings

Findings are sorted by level: **quality**, then **attention**, then **typical**, then **info**.

### Measurement quality

| ID | Shown when |
|---|---|
| `quality.contact` | The strap reports no electrode contact |
| `quality.stale` | Nothing received for > 5 s |
| `quality.collecting` | Not enough intervals for analysis yet |
| `quality.noBeats` | The strap reports 0/min, or more than 40 % of consecutive intervals jump by more than ×2.2. All other findings and the metrics are then hidden. |
| `quality.artefacts` | < 80 % of the intervals in the window were accepted |
| `quality.filling` | Window less than 80 % full |

**Why `quality.noBeats` exists:** on 2026-12-04, a Polar H10 with poor electrode contact sent ECG with no QRS complexes. It kept reporting a steady 60–69/min and "skin contact", while its R-R intervals were random (255–5012 ms).
- **Why not the share of accepted intervals:** it cannot separate this from a genuinely irregular rhythm. Atrial fibrillation must be reported, not hidden.
- **What separates them:** the jump ratio between consecutive intervals.
  - Two poor-contact recordings scored 0.53 and 0.55.
  - Regular rhythms, marked sinus arrhythmia (±45 % over 4 beats) and random 250–550 ms intervals scored 0.
  - An extreme ±45 % swing every third beat scored 0.34.

### Heart rate

| ID | Rule | Reference |
|---|---|---|
| `rate.inRange` | Mean heart rate inside the subject's resting range | Dogs 70–120/min (Merck). Humans 60–100/min (AHA). |
| `rate.above` | Above the range. Level is *attention* for adult dogs, *info* for puppies and humans. | Agility mean 117, peaks ≈ 267/min. Stress adds 15–50/min. |
| `rate.below` | Below the range. Level is *info*, or *attention* for a dog below 45/min. | 24-h Holter minimum in healthy dogs ≈ 42/min. |
| `rate.rising` / `rate.falling` | Trend ≥ 5/min per minute | — |
| `human.zone` | Human only: % of HRmax | HRmax = 208 − 0.7 × age (Tanaka). Moderate 50–70 %, vigorous 70–85 % (AHA). |

#### Dog subject groups

The groups (≤ 10 kg, 10–20 kg, > 20 kg, puppy ≤ 12 months) only change the "dogs lying still at home" median shown in the text:

| Group | Home median |
|---|---|
| ≤ 10 kg | 65/min |
| 10–20 kg | 62/min |
| > 20 kg | 59.5/min |
| Puppy | 78.5/min |

No authoritative size-specific clinic ranges were found. The gap between the clinic range (70–120) and home medians (≈ 60) fits a white-coat effect, but no dog study quantifies one.

### Rhythm and breathing

| ID | Rule | Reference |
|---|---|---|
| `rhythm.rsa` (*typical*) | Breathing peak found and HF ≥ 50 n.u. | ACVIM 2019 MMVD consensus: marked sinus arrhythmia with a slow rate goes with fewer clinical signs. RSA falls as MMVD advances (Baisan 2024) and is abolished by atropine. |
| `resp.dogFast` (*attention*) | Dog, breathing estimate > 30/min | Sleeping respiratory rate: healthy ≈ 13/min, generally < 30 (Rishniw 2012). Subclinical heart disease ≈ 16 (Ohad 2013). ACVIM: a rise above the dog's own baseline is the key sign. |
| `rhythm.lowVariability` | Dog, no breathing peak, RMSSD < 20 ms, ≥ 80 % accepted | Clinic median RMSSD 57 ms (Baisan 2020) |
| `hrv.dog` | Always for dogs | Baisan 2020: SDNN 62, RMSSD 57 ms (IQR 33–121), pNN50 28 %. Kimura 2024 reports values about five times higher, so there is no single norm. |
| `hrv.human` | Always for humans | Nunan 2010: RMSSD 42 ± 15 ms (19–75), SDNN 50 ± 16 ms |
| `rhythm.premature` (*attention*) | ≥ 1 short–long pair | Premature-beat pattern: compensatory pause, pair ≈ 2 × normal interval |
| `rhythm.vvti` | Dog, ≥ 20 consecutive normal intervals. Level is *attention* if < 6.7 **and** the mean rate is not above the resting range; a fast rate lowers VVTI by itself. | See *VVTI reference values* |
| `rhythm.lfhf` | ≥ 114 s of beats in the window | Task Force 1996. LF/HF does not cleanly index sympathovagal balance (Billman 2013, via Shaffer & Ginsberg 2017). |

Notes on these rules:

- **`resp.dogFast` caveat:** the estimate only works asleep or fully at rest. Panting (≈ 320/min) is far above what beat sampling can resolve.
- **Units for VVTI:** the variance is taken in ms². The original papers don't state units, but ms² is the only reading consistent with their values.

#### VVTI reference values

| Group | VVTI |
|---|---|
| Healthy French Bulldogs | 8.8 ± 1.4 |
| MMVD stage B1 | 8.6 |
| MMVD stage B2 | 7.3 |
| MMVD stage C (heart failure) | 5.6 |

- Reported heart-failure cut-offs are 6.66–6.75.
- VVTI falls as heart rate rises, and is higher in brachycephalic breeds.

## Gaps: no citable source found

- Dog resting heart-rate ranges by body size.
- How common RSA is in healthy resting dogs.
- A healthy-dog VVTI reference for non-brachycephalic breeds.
- Canine HRV frequency bands, and validation of "HF peak = breathing rate" in dogs.
- Recovery benchmarks after exercise in dogs.
- The popular "> 30–35 breaths/min → contact the vet" rule. It is not in the ACVIM consensus, which gives no number.

## Sources

Tags: **FT** = full text read; **Abs** = abstract or snippet only; **2nd** = cited by another paper.

**Dog heart rate**

- Merck Veterinary Manual, resting heart rates table (FT): https://www.merckvetmanual.com/multimedia/table/resting-heart-rates
- 24-h Holter in 60 healthy dogs (Abs): https://pubmed.ncbi.nlm.nih.gov/20634163/
- AI-COLLAR, 703 dogs at home (FT): https://pmc.ncbi.nlm.nih.gov/articles/PMC12477687
- Greyhounds, hospital vs home (Abs): https://pubmed.ncbi.nlm.nih.gov/21615497/
- Agility Holter (Abs): https://mdpi.com/2076-2615/14/12/1818
- Stress and dog heart rate (Abs): https://www.frontiersin.org/articles/10.3389/fvets.2021.641871/full

**Rhythm**

- ACVIM 2019 MMVD consensus (FT): https://pmc.ncbi.nlm.nih.gov/articles/PMC6524084/
- Baisan 2024, RSA and MMVD (Abs): https://pubmed.ncbi.nlm.nih.gov/39232472/
- Moïse et al. 2019, canine rhythm and atropine (FT): https://www.frontiersin.org/articles/10.3389/fphys.2019.01548/full

**VVTI**

- Häggström 1996 (Abs): https://pubmed.ncbi.nlm.nih.gov/8656596/
- López-Alvarez 2014 (FT): https://pmc.ncbi.nlm.nih.gov/articles/PMC4857969
- Doxey & Boswood 2004 (Abs): https://pubmed.ncbi.nlm.nih.gov/15214514/
- MMVD stages and cut-off (FT): https://www.scielo.br/j/pvb/a/BRdhfGmcssgBR8pwfP9XdGb/?lang=en
- French Bulldogs (Abs): https://boris.unibe.ch/137182/1/SAT_12_2019_Trauffler.pdf

**Dog HRV**

- Baisan 2020 (FT): https://pmc.ncbi.nlm.nih.gov/articles/PMC7105988
- Kimura 2024 (FT): https://pmc.ncbi.nlm.nih.gov/articles/PMC10966429
- Billman 2013, canine HF band (FT): https://www.frontiersin.org/articles/10.3389/fphys.2013.00222/full

**Breathing**

- Rishniw 2012 (Abs): https://pubmed.ncbi.nlm.nih.gov/22240295/
- Ohad 2013 (Abs): https://pubmed.ncbi.nlm.nih.gov/24004231/
- Porciello 2016 (Abs): https://pubmed.ncbi.nlm.nih.gov/26639825/
- Panting frequency, Crawford 1962 (Abs): https://scilit.com/publications/0142868df2c68085c2c721366db85a7a

**Humans**

- AHA target heart rates (FT): https://www.heart.org/en/healthy-living/fitness/fitness-basics/target-heart-rates
- Spodick, normal sinus rate (Abs): https://sma.org/southern-medical-journal/article/normal-sinus-heart-rate-appropriate-rate-thresholds-for-sinus-tachycardia-and-bradycardia/
- Tanaka 2001 (Abs): https://pubmed.ncbi.nlm.nih.gov/11153730/
- Nunan 2010 (Abs): https://pubmed.ncbi.nlm.nih.gov/20663071/
- Shaffer & Ginsberg 2017 (FT): https://www.frontiersin.org/journals/public-health/articles/10.3389/fpubh.2017.00258/full
- Task Force 1996 (not read): https://pubmed.ncbi.nlm.nih.gov/8737210/

**Artefacts and ectopy**

- Malik 20 % rule (2nd): https://pmc.ncbi.nlm.nih.gov/articles/PMC6158074
- Kubios HRV User's Guide (FT): https://www.kubios.com/downloads/Kubios_HRV_Users_Guide.pdf
- Lipponen & Tarvainen 2019 (Abs): https://informahealthcare.com/doi/abs/10.1080/03091902.2019.1640306
- Premature ventricular complex (Abs): https://litfl.com/premature-ventricular-complex-pvc-ecg-library/
- Poincaré metrics, PhysioNet (FT): https://www.physionet.org/content/pcst/1.0.0/Tools/HRV_Metrics_Tools/PoincareMetrics.m
