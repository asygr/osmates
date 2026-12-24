import OSMatesMobileDomain
import OSMatesMobilePresentation
import SwiftUI

// Which Macs the person's Apple Watch may reach.
struct WatchSettingsView: View {
    let model: WatchModel
    @Environment(AppModel.self) private var app
    @Environment(ActionModel.self) private var actions

    var body: some View {
        Form {
            switch model.state.link {
            case .noWatch:
                Label("No Apple Watch is paired with this iPhone.", systemImage: "applewatch.slash")
            case .noApp:
                Label(
                    "Install OSMates on your Apple Watch. The Watch app on this iPhone has it under Available Apps.",
                    systemImage: "applewatch")
            case .notOpened:
                Label("Open OSMates on your Apple Watch once.", systemImage: "applewatch")
            case .ready(let watch): macs(of: watch)
            }
        }
        .navigationTitle(Text(verbatim: "Apple Watch"))
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: model.failures) { _, new in
            guard let id = new.first(where: { $0.value == .cannotConfirm })?.key else { return }
            actions.needsHelp(with: id)
        }
    }

    @ViewBuilder private func macs(of watch: WatchIntroduction) -> some View {
        Section {
            if app.own.macs.isEmpty { Text("Add a Mac to this iPhone first.") }
            ForEach(app.own.macs) { mac in
                MacToggle(model: model, mac: mac, watch: watch)
            }
        } header: {
            Text(verbatim: watch.name)
        } footer: {
            Text(
                "Your Apple Watch shows the machines of these Macs and what agents ask. It has keys of its own. An answer that needs Face ID or your passcode is given on your iPhone or Mac."
            )
        }
    }
}

private struct MacToggle: View {
    let model: WatchModel
    let mac: MacSnapshot
    let watch: WatchIntroduction

    private var isOn: Binding<Bool> {
        Binding {
            // As the person set it, while the Mac is asked.
            model.state.macIDs.contains(mac.id) != model.asking.contains(mac.id)
        } set: { isOn in
            let reason = String(
                localized: "Let your Apple Watch use “\(mac.mac.name)”", comment: "Confirmed with Touch ID")
            Task { await model.set(isOn, on: mac.id, reason: reason) }
        }
    }

    var body: some View {
        Toggle(isOn: isOn) {
            Text(verbatim: mac.mac.name)
            if model.asking.contains(mac.id) {
                Text("Asking your Mac…")
            } else if let failure = model.failures[mac.id], failure != .cannotConfirm {
                Text(verbatim: failure.text(mac: mac.mac.name))
            } else if !mac.isCurrent {
                Text(verbatim: mac.status)
            }
        }
        .disabled(!mac.isCurrent || model.asking.contains(mac.id))
    }
}
