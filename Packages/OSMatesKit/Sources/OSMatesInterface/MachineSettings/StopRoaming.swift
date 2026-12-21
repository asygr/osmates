import SwiftUI

// Stop Roaming… and Stop Roaming on This Mac Only…, which Machine Settings > General and the Overview of a machine whose
// first checkpoint stopped offer, `stopping` true for the second (ADR-0260 point 23).
struct StopRoamingButtons: View {
    @Binding var stopping: Bool?
    let isEnabled: Bool
    let identifier: String

    var body: some View {
        Button(String(localized: "Stop Roaming on This Mac Only…", bundle: .module)) { stopping = true }
            .disabled(!isEnabled)
            .help(String(localized: "For a store this Mac can’t reach", bundle: .module))
            .accessibilityIdentifier("\(identifier).stopHere")
        Button(String(localized: "Stop Roaming…", bundle: .module)) { stopping = false }
            .disabled(!isEnabled)
            .accessibilityIdentifier("\(identifier).stop")
    }
}

extension View {
    func stopRoamingDialog(
        _ stopping: Binding<Bool?>, machine: String, store: String, stop: @escaping (Bool) -> Void
    ) -> some View {
        confirmationDialog(
            stopping.wrappedValue == true
                ? Text("Stop roaming “\(machine)” on this Mac only?", bundle: .module)
                : Text("Stop roaming “\(machine)”?", bundle: .module),
            isPresented: Binding(
                get: { stopping.wrappedValue != nil }, set: { if !$0 { stopping.wrappedValue = nil } }),
            titleVisibility: .visible, presenting: stopping.wrappedValue
        ) { local in
            Button(role: .destructive) {
                stop(local)
            } label: {
                local
                    ? Text("Stop Roaming on This Mac Only", bundle: .module) : Text("Stop Roaming", bundle: .module)
            }
        } message: { local in
            if local {
                Text(
                    "The store keeps “\(machine)”’s checkpoints and pointer. Another Mac of “\(store)” can still move it, by force, or plainly when a park of it here may have landed, and then two copies run: this one, and that Mac’s from the last checkpoint.",
                    bundle: .module)
            } else {
                Text(
                    "Its checkpoints leave “\(store)”, and it stays on this Mac as a machine that doesn’t roam.",
                    bundle: .module)
            }
        }
    }
}
