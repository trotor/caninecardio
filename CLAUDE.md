# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## What this is

CanineCardio is an experimental iOS research app that records a raw accelerometer, gyroscope and microphone signal with an iPhone resting on a dog's chest. It then looks for candidate heartbeats in the chest-wall vibration (seismocardiogram). It is **not** a medical or veterinary device. Wording in the code, UI and docs must not claim diagnostic ability. Intervals are *mechanical* beat intervals, not ECG R-R intervals. Use "candidate beats", "rhythm variability" and "possible respiratory modulation".

## Commands

```sh
# Library tests (macOS, XCTest). All analysis logic lives here.
cd CardioKit && swift test
swift test --filter SignalProcessingTests.FilterTests                              # one test class
swift test --filter ValidationTests.SyntheticValidationTests/testRegularRhythm     # one test

# Compile the iOS-only acquisition code (CoreMotion/AVAudioEngine are #if os(iOS))
cd CardioKit && xcodebuild build -scheme CardioKit-Package -destination 'generic/platform=iOS Simulator' -quiet
# Same tests on the Simulator
cd CardioKit && xcodebuild test -scheme CardioKit-Package -destination 'platform=iOS Simulator,name=iPhone 17'

# App build (unsigned, as in CI)
xcodebuild build -project CanineCardio.xcodeproj -scheme CanineCardio \
  -destination 'generic/platform=iOS Simulator' CODE_SIGNING_ALLOWED=NO -quiet

# Regenerate the synthetic example sessions
swift run --package-path CardioKit cardio-synth examples/synthetic

# Offline analysis (Python 3.10+, numpy/scipy/matplotlib)
pip install -r analysis/requirements.txt
python analysis/analyze_session.py examples/synthetic/SYNTHETIC-regular [--out DIR] [--reference r_peaks.csv]
```

CI (`.github/workflows/ci.yml`) runs all of the above on GitHub's latest stable Xcode, which is older than the Xcode 27.2 used locally. Code must therefore also compile with the older compiler.

## Project setup

- `project.yml` (XcodeGen) is the source of truth for the app target. CI regenerates `CanineCardio.xcodeproj` from it, so put target and Info.plist changes in `project.yml` and then run `xcodegen generate`. Don't edit only the `.pbxproj`.
- Swift 6 language mode with `SWIFT_STRICT_CONCURRENCY: complete`. iOS 18+ and macOS 15+ (macOS only for tests and the CLI).
- Signing: `Config/Signing.xcconfig` holds placeholders only and includes the git-ignored `Config/Signing.local.xcconfig` (real team and bundle ID). Never commit a team ID or the real bundle ID into tracked config.
- The iOS Simulator has no motion sensors. Real recordings need a device.
- Releases and TestFlight: follow `docs/RELEASE.md` and add an entry to its log.

## Architecture

The core design rule: **acquisition, processing and UI are separate, and every analysis step runs on recorded data**, so it is all testable on macOS and reproducible offline. `docs/ARCHITECTURE.md` has the full picture.

- `CanineCardio/`: SwiftUI app (Record, Monitor, Sessions, About tabs). Monitor analyses the strap's R-R stream live without saving (`HRVAnalysis`, `HeartRateInterpretation`); every interpretation and reference value is sourced in `docs/INTERPRETATION.md`, so keep the two in step. `AppModel` in `App/CanineCardioApp.swift` always builds the **real** `CoreMotionSource` and `MicrophoneSource`. Fakes belong only in test targets.
- `CardioKit/` is the Swift package. Module dependencies run strictly downward to `CardioCore`:
  - `CardioCore`: value types (`Vector3Sample`, `MotionSeries`, `SessionMetadata`), `SamplingStatistics`, the mutex-protected `LiveRingBuffer`.
  - `Acquisition`: the `MotionSource`/`AudioSource`/`ReferenceStrapSource` protocols with hardware implementations (`CoreMotionSource`, `MicrophoneSource` iOS-only; `PolarH10Source`, CoreBluetooth), plus cross-platform orchestration that is unit-tested on macOS: `CaptureGate` (the recording window on the uptime clock, shared by motion and audio), `MotionCapture`, `AudioTapProcessor` and `MeasurementSession` (`@MainActor @Observable` state machine).
  - `Storage`: `SessionStore` session folders, CSV writer/reader, `BeatAnnotations` (`beats.json`, the manual beat corrections).
  - `SignalProcessing`: Butterworth SOS filters plus `filtfilt` (magnitude responses checked against scipy values from `analysis/reference_values.py`), resampling, envelopes, `PeakDetector`, `BeatIntervals`, artifact masks, `BeatMatcher` scoring, and `CandidateBeatPipeline`, which ties them together. All tunables are in `Config` structs, and the defaults were chosen on synthetic data only.
  - `SyntheticData` + `cardio-synth`: labelled synthetic scenarios with ground truth. Synthetic sessions must always carry `isSynthetic: true` and the `SYNTHETIC-` prefix.

### Invariants that are easy to break

- **Sensor callbacks do only cheap work**: no disk I/O, no UI pushes, no allocation. The live UI *pulls* from ring buffers via a 15 Hz `TimelineView`.
- **Core Motion handlers and the audio tap block are built in `nonisolated static` functions.** Defined inside `@MainActor` code, they inherit main-actor isolation and trap at runtime when called on a background thread.
- **Timing**: every sample keeps its own sensor timestamp on the monotonic uptime clock. Never assume even spacing or align by row index, and never use wall-clock time for alignment. Audio frame *k* is at `firstFrameUptimeS + k / sampleRateHz`. See `docs/SYNCHRONIZATION.md`.
- **Export format** (README "Data format"): CSV column names and `metadata.json` fields are read by `analysis/analyze_session.py` and by external users. `metadata.json` is written last, and a folder without it counts as incomplete. Keep the Swift writer, the Python reader and `examples/synthetic/` in step.
- **Reliability gate**: the pipeline reports rate, SD and RMSSD only when every check in its reliability summary passes, including the median-interval-vs-envelope-period check that catches doubled detection. `ValidationTests.testReliableImpliesAccurateAcrossScenariosAndSeeds` asserts the safety property that *a reliable verdict always comes with an accurate result*. Don't loosen thresholds to make a recording "pass".
- **Polar H10 reference strap** (`PolarProtocol.swift`, `PolarH10Source.swift`, `StrapCapture`, `Storage/StrapRecording.swift`): the strap has its *own* clock, so its data is kept by *receive* time around the window and mapped onto uptime when saved (`StrapClockMapping`, a lower-envelope fit of frame timestamp vs receive time). R-R beat times are rebuilt from cumulative intervals (`RRBeatReconstruction`). The strap must never fail a recording, and its ECG stream must be stopped on disconnect/backgrounding (the H10 otherwise keeps streaming). The BLE byte layouts follow polar-ble-sdk; the 24-bit sample byte order (`PolarPMD.ecgSamplesAreLittleEndian`) and nanosecond timestamps are unconfirmed on hardware.
- **Debug launch arguments** (`-CCTab`, `-CCOpenSession`, `-CCAutoPreview`, `-CCScrollTo`, `-CCAudioSelfTest`, `-CCDemoStrap` = synthetic strap for the Monitor tab in the Simulator) exist only under `#if DEBUG` and must stay out of release builds.

## Docs to keep in sync

- `README.md` and `README_fi.md` (Finnish) mirror each other. Update both.
- Measurement results are logged with dates in `docs/VALIDATION.md` and `docs/SYNCHRONIZATION.md`. Plans and decisions go in `docs/ROADMAP.md`.
