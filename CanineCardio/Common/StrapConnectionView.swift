import Acquisition
import SwiftUI

/// Connect/disconnect control for the Polar H10, shared by the Record and Monitor tabs. The
/// connection itself belongs to the session, so both tabs see the same strap.
struct StrapConnectionRow: View {
    let session: MeasurementSession
    var locked = false

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text("Polar H10").font(.callout)
                Text(session.strapEnabled
                     ? "Connected strap is shared by Record and Monitor."
                     : "Wear the strap with moistened electrodes, then connect. No pairing in Settings is needed.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if session.strapEnabled {
                Button("Disconnect") { session.disconnectStrap() }
                    .buttonStyle(.bordered)
            } else {
                Button("Connect") { session.connectStrap() }
                    .buttonStyle(.borderedProminent)
            }
        }
        .disabled(locked)
    }
}

extension StrapStatus {
    var displayText: String {
        let name = deviceName ?? "strap"
        return switch state {
        case .disconnected: "Strap disconnected"
        case .unavailable(let why): why
        case .searching: "Searching for a Polar H10… (wear it so that it wakes up)"
        case .connecting(let step): "\(name): \(step)"
        case .connected: "\(name): connected, waiting for ECG"
        case .streaming: "\(name): streaming ECG and heart rate"
        }
    }

    var displayColor: Color {
        switch state {
        case .streaming: .green
        case .unavailable: .red
        default: .orange
        }
    }
}
