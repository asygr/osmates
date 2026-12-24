import OSMatesPresentation
import SwiftUI

// A device in Settings that couldn't be removed.
struct DeviceFailureAlert: ViewModifier {
    let devices: PairedDevicesModel?

    func body(content: Content) -> some View {
        content.alert(
            isPresented: Binding(get: { devices?.failure != nil }, set: { if !$0 { devices?.failure = nil } }),
            error: devices?.failure.map {
                RecoverableFailure(
                    title: String(localized: "The paired device wasn’t changed.", bundle: .module), error: $0,
                    performing: [])
            }
        ) { _ in
            Button(role: .cancel) {
            } label: {
                Text("OK", bundle: .module)
            }
            .keyboardShortcut(.defaultAction)
        } message: { failure in
            Text(verbatim: failure.recoverySuggestion ?? "")
        }
    }
}
