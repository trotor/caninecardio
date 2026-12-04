#if DEBUG
import Acquisition
import CardioCore
import Foundation

/// DEBUG-only stand-in for the Polar H10 (launch argument `-CCDemoStrap`), so the Monitor tab
/// can be checked and screenshotted in the Simulator, which has no Bluetooth. Its data is
/// SYNTHETIC: a dog-like rhythm of ~85/min with marked respiratory sinus arrhythmia at
/// 18 breaths/min and an occasional premature beat. Never part of a release build.
@MainActor
final class DemoStrapSource: ReferenceStrapSource {
    private var task: Task<Void, Never>?
    private(set) var status = StrapStatus()

    func connect(capture: StrapCapture) {
        status = StrapStatus(state: .streaming, deviceName: "SYNTHETIC demo strap", controlPointMessage: "demo data, not a measurement")
        task?.cancel()
        task = Task.detached {
            let start = ProcessInfo.processInfo.systemUptime
            var beat = start - 600          // pre-fill ten minutes of history
            var pending = [Double]()
            var nextNotify = beat + 1
            var nextECG = ProcessInfo.processInfo.systemUptime
            var k = 0
            while !Task.isCancelled {
                let now = ProcessInfo.processInfo.systemUptime
                while beat < now {
                    k += 1
                    var rr = 60.0 / 85 * (1 + 0.22 * sin(2 * .pi * 18 / 60 * beat))
                    if k % 97 == 0 { rr *= 0.6 } else if k % 97 == 1 { rr *= 1.4 }
                    beat += rr
                    pending.append(rr)
                    if beat >= nextNotify {
                        capture.appendHeartRate(HeartRateMeasurement(bpm: Int(60 / rr), sensorContact: .detected,
                                                                     rrIntervalsS: pending), receivedAt: beat + 0.02)
                        pending = []
                        nextNotify = beat + 1
                    }
                }
                if now >= nextECG {
                    // 26 samples per 0.2 s: a crude QRS spike once per ~0.7 s.
                    let samples = (0..<26).map { i -> Int32 in
                        let t = nextECG + Double(i) / 130
                        let phase = (t * 85 / 60).truncatingRemainder(dividingBy: 1)
                        return Int32(phase < 0.03 ? 1500 : (phase < 0.06 ? -300 : 40 * sin(t * 6)))
                    }
                    capture.appendECG(sensorTimeNs: UInt64(nextECG * 1e9), samplesMicroV: samples, receivedAt: now)
                    nextECG += 0.2
                }
                try? await Task.sleep(for: .milliseconds(50))
            }
        }
    }

    func disconnect() {
        task?.cancel()
        task = nil
        status = StrapStatus()
    }
}
#endif
