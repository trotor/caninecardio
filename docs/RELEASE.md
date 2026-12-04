# Releases

The app is distributed by Inetor Oy (team `TTND84D98U`). Signing identity and bundle ID come from the git-ignored `Config/Signing.local.xcconfig`; the repository itself contains only placeholders.

## How to ship a new TestFlight build

1. Bump `CURRENT_PROJECT_VERSION` (must always go up). Bump `MARKETING_VERSION` when the user-facing version changes. Commit and push first, so the build matches a commit.
2. Archive:
   ```sh
   xcodebuild -project CanineCardio.xcodeproj -scheme CanineCardio -configuration Release \
     -destination generic/platform=iOS -archivePath build/CanineCardio.xcarchive \
     -allowProvisioningUpdates MARKETING_VERSION=<x.y.z> CURRENT_PROJECT_VERSION=<n> archive
   ```
3. Export with manual signing: Apple Distribution certificate + App Store profile "CanineCardio App Store", `method app-store-connect`, `signingStyle manual`.
4. Upload: `xcrun altool --upload-app --type ios -f <ipa> --apiKey $ASC_KEY_ID --apiIssuer $ASC_ISSUER_ID`.
5. Wait for the build to reach `VALID`. The internal TestFlight group "Inetor" has access to all builds, so no further step is needed for internal testing.

Release checks:
- `ITSAppUsesNonExemptEncryption = false` and `PrivacyInfo.xcprivacy` must be in the archive.
- DEBUG launch options must be absent from the release binary.
- Test on a physical iPhone with the newest iOS.

## Log

### 2026-12-04: 0.2.0 (5), live ECG fix
- Fix: on a real H10 the live ECG trace jumped or folded back about every 0.5 s, because each frame was placed by its Bluetooth receive time. It now follows the strap's own clock (`LiveECGClock`). Saved recordings were not affected.
- Built from commit `4e3ad9d`, delivery `86058058-fbbb-4e4c-9de0-3c97a814fd50`. Release checks passed.
- Processed to `VALID` (2026-12-04 13:03); the internal group "Inetor" gets it automatically.

### 2026-12-04: 0.2.0 (4), Monitor tab
- New: Monitor tab for live H10 heart rate, R-R and ECG without saving. It shows HRV analysis (time domain, Poincaré, LF/HF, breathing estimate, VVTI) and sourced interpretations (`docs/INTERPRETATION.md`). No new permissions or data flows.
- Built from commit `8db5064`, delivery `0f39b415-24ed-4e97-9c3d-ce251dcbd4f5`, same export and upload as build 3. Release checks passed: encryption flag false, privacy manifest present, no DEBUG launch arguments in the binary.
- Processed to `VALID` (2026-12-04 11:54); the internal group "Inetor" gets it automatically.

### 2026-12-04: 0.2.0 (2) and (3), Polar H10 reference strap
- New: Polar H10 over Bluetooth LE (heart rate, R-R intervals, raw 130 Hz ECG) recorded with each session; new `NSBluetoothAlwaysUsageDescription`. Data stays on the device, so the privacy declarations are unchanged (no collection, no tracking).
- Build 2 from commit `75cb1a2`, delivery `3b9457c0-fe48-41a8-b644-a942c99c8f45`.
- Build 3 from commit `f18abdf` (adds overflow-safe strap timestamp arithmetic), delivery `aadac8d3-743b-4e8e-a0ef-ddbce25fe1c4`. Use build 3.
- Manual-signing export (`build/ExportOptions.plist`: app-store-connect, manual, profile "CanineCardio App Store", valid to 2027-05-11), upload with `altool` and the team API key. Warning 90984 (visionOS) as before.
- Both builds processed to `VALID` (2026-12-04 00:24); internal group "Inetor" (access to all builds) gets them automatically. Not yet verified on a real H10: ECG sample byte order and timestamp units (see the first-run checklist in the conversation notes).

### 2026-11-21: 0.1.0 (1), first TestFlight build
- App Store Connect app "CanineCardio Research", Apple ID 6837692732, bundle `fi.inetor.caninecardio`, SKU `caninecardio`, primary language en-US.
- Built from commit `357464a`. Upload delivery `b9938587-5eae-4328-85d6-466c82b3a759`; processing state `VALID`. Internal TestFlight state `IN_BETA_TESTING`.
- Internal group "Inetor" (2 team members, access to all builds).
- Upload warning 90984: `UIRequiredDeviceCapabilities = accelerometer` is not supported on visionOS, so the app is not offered on Vision Pro. Intended.
- "What to Test" was not set: the API no longer accepts `whatToTest` on `betaBuildLocalizations`. It can be set in the web UI if needed.
- Not done yet:
  - external TestFlight (needs a privacy policy at `inetor.fi/caninecardio/privacy.html` and Beta App Review);
  - App Store submission (planned after the Polar H10 validation; see the review risks in the conversation notes in docs/ROADMAP.md).
