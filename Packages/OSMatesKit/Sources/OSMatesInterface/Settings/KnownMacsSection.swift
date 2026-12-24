import OSMatesDomain
import OSMatesPresentation
import SwiftUI

// Settings > Remote: the Macs that may use this one, each with whether it may send its machines here, and the Macs this
// one uses (ADR-0279). A pair of Macs that use each other is in both lists.
struct KnownMacsSection: View {
    let known: KnownMacsModel
    let devices: PairedDevicesModel
    let roaming: RoamingSettingsModel?
    let connect: () -> Void
    let pair: () -> Void
    @State private var removing: Removal?

    private enum Removal: Hashable {
        case uses(PairedDevice)
        case used(DeviceReference)

        var name: String {
            switch self {
            case .uses(let device): device.name
            case .used(let mac): mac.name
            }
        }
    }

    // One of a store that both Macs use.
    private struct Sender: Identifiable, Hashable {
        var id: String
        var name: String
    }

    private var users: [PairedDevice] {
        devices.devices.filter { $0.kind == .mac }.sorted { $0.pairedAt < $1.pairedAt }
    }

    private var senders: [Sender] {
        var found: [String: Sender] = [:]
        for store in roaming?.stores ?? [] {
            for mac in store.devices?.macs ?? [] where mac.device != store.devices?.thisMac {
                found[mac.device] = Sender(id: mac.device, name: mac.name ?? mac.fingerprint.short)
            }
        }
        return found.values.sorted { ($0.name, $0.id) < ($1.name, $1.id) }
    }

    var body: some View {
        Group {
            Section {
                if users.isEmpty, known.macs.isEmpty {
                    Text("No Mac is paired yet.", bundle: .module)
                }
                ForEach(users) { mac in
                    row(mac.name, KnownMacsWords.uses(mac)) { removing = .uses(mac) }
                        .accessibilityIdentifier("settings.remote.mac.\(mac.id)")
                    if !senders.isEmpty || mac.sendsAs != nil {
                        arrivals(of: mac)
                    }
                }
                ForEach(known.macs) { mac in
                    row(mac.name, KnownMacsWords.used(mac)) { removing = .used(mac.reference) }
                        .accessibilityIdentifier("settings.remote.knownMac.\(mac.id)")
                }
                ButtonRow(alignment: .trailing) {
                    Button(action: connect) {
                        Text("Connect to a Mac…", bundle: .module)
                    }
                    .help(Text("Pair with a Mac that has Pair a Mac… open", bundle: .module))
                    .accessibilityIdentifier("settings.remote.connect")
                    Button(action: pair) {
                        Text("Pair a Mac…", bundle: .module)
                    }
                    .disabled(!devices.isServed)
                    .help(Text("Let a Mac that chooses Connect to a Mac… pair with this one", bundle: .module))
                    .accessibilityIdentifier("settings.remote.pair")
                }
            } header: {
                Text(SettingsItem.pairedMacs.title)
            } footer: {
                Text(
                    "To pair, choose Pair a Mac… here, which needs This Network on. On the other Mac, choose Connect to a Mac… in Settings > Remote and pick this Mac. Both then show a number to compare.",
                    bundle: .module
                )
                .foregroundStyle(.primary)
                .accessibilityIdentifier("settings.remote.pairingHelp")
            }
        }
        .settingsItem(.pairedMacs)
        .task { await known.follow() }
        .task { if roaming?.stores == nil { await roaming?.reload() } }
        .confirmationDialog(
            Text("Unpair “\(removing?.name ?? "")”?", bundle: .module),
            isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
            titleVisibility: .visible
        ) {
            Button(role: .destructive) {
                guard let removing else { return }
                Task {
                    switch removing {
                    case .uses(let device): await devices.remove(device)
                    case .used(let mac): await known.forget(mac)
                    }
                }
            } label: {
                Text("Unpair", bundle: .module)
            }
        } message: {
            switch removing {
            case .uses?:
                Text(
                    "Its connections and its agents’ sessions here end now, with their hold on machines. Pair again to connect.",
                    bundle: .module)
            case .used?:
                Text(
                    "Its machines no longer show in this Mac’s library. It keeps this Mac in its own list until you unpair it there.",
                    bundle: .module)
            case nil: EmptyView()
            }
        }
        .alert(
            isPresented: Binding(get: { known.failure != nil }, set: { if !$0 { known.failure = nil } }),
            error: known.failure.map {
                RecoverableFailure(
                    title: String(localized: "The Mac wasn’t unpaired.", bundle: .module), error: $0, performing: [])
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

    private func row(_ name: String, _ detail: String, unpair: @escaping () -> Void) -> some View {
        LabeledContent {
            Button(action: unpair) {
                Text("Unpair…", bundle: .module)
            }
            .accessibilityLabel(Text(verbatim: RemoteWords.unpair(name)))
        } label: {
            Text(verbatim: name)
            Text(verbatim: detail)
                .foregroundStyle(.primary)
        }
        .accessibilityElement(children: .contain)
    }

    // Its key for this Mac and its name in a store are two things, so the person says which one it is.
    private func arrivals(of mac: PairedDevice) -> some View {
        Picker(
            selection: Binding(
                get: { mac.sendsAs }, set: { chosen in Task { await devices.allowArrivals(from: mac, as: chosen) } })
        ) {
            Text("Off", bundle: .module).tag(String?.none)
            ForEach(senders) { sender in
                Text(verbatim: sender.name).tag(Optional(sender.id))
            }
            // Its store is gone or can't be read now.
            if let kept = mac.sendsAs, !senders.contains(where: { $0.id == kept }) {
                Text("A Mac of another store", bundle: .module).tag(Optional(kept))
            }
        } label: {
            Text("Let “\(mac.name)” send machines here", bundle: .module)
            Text("Choose its name in the store both Macs use for roaming.", bundle: .module)
                .foregroundStyle(.primary)
        }
        .accessibilityIdentifier("settings.remote.arrivals.\(mac.id)")
    }
}

enum KnownMacsWords {
    static func uses(_ mac: PairedDevice) -> String {
        String(localized: "Uses this Mac", bundle: .module) + "\n" + DeviceWords.lastUsed(mac)
    }

    static func used(_ mac: KnownMac) -> String {
        let place = (mac.lastAddress ?? mac.addresses.first)?.host ?? ""
        return String(localized: "This Mac uses it at \(place)", bundle: .module)
    }
}
