import OSMatesMobileDomain
import OSMatesMobilePresentation
import SwiftUI

struct SettingsView: View {
    @Environment(AppModel.self) private var app
    @Environment(Navigation.self) private var navigation

    var body: some View {
        @Bindable var navigation = navigation
        NavigationStack(path: $navigation.settings) {
            Form {
                Section("Macs") {
                    ForEach(app.library.macs) { mac in
                        NavigationLink(value: SettingsRoute.mac(mac.id)) {
                            VStack(alignment: .leading) {
                                Text(verbatim: mac.mac.name)
                                Text(verbatim: mac.status)
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                    Button("Add a Mac…") { navigation.adding = app.addMac() }
                }
                Section {
                    if app.isDemo {
                        Button("Leave Demo") { app.leaveDemo() }
                    } else {
                        Button("Try the Demo") {
                            app.startDemo()
                            navigation.tab = .machines
                        }
                    }
                } footer: {
                    Text("The demo shows a Mac with example machines. It needs no Mac of yours.")
                }
                Section {
                    NavigationLink("About OSMates", value: SettingsRoute.about)
                }
            }
            .navigationTitle("Settings")
            .navigationDestination(for: SettingsRoute.self) { route in
                switch route {
                case .mac(let id): MacSettingsView(id: id)
                case .about: AboutView()
                case .licenses: LicensesView()
                case .license(let name): LicenseView(name: name)
                }
            }
        }
        .onChange(of: app.isDemo) { navigation.settings = [] }
    }
}

@MainActor extension MacSnapshot {
    var status: String {
        switch state {
        case .connected(let address):
            switch address.kind {
            case .localName, .localNetwork: String(localized: "Connected on this network")
            case .vpn, .tailnetName: String(localized: "Connected over your VPN")
            case .unknown: String(localized: "Connected")
            }
        case .connecting(after: nil), .paused: String(localized: "Connecting…")
        case .connecting(after: let failure?), .failed(let failure): MacNotice(failure, mac: mac).shortText
        }
    }
}

@MainActor extension MacNotice {
    // For a line under the Mac's name.
    fileprivate var shortText: String {
        switch self {
        case .noNetwork: String(localized: "No network")
        case .localNetworkOff: String(localized: "Local Network is off")
        case .vpnNeeded, .unreachable, .otherComputer, .refused: String(localized: "Can’t be reached")
        case .removed: String(localized: "Removed this \(Device.name)")
        case .maybeRemoved: String(localized: "May have removed this \(Device.name)")
        case .updateMac: String(localized: "Needs an update of OSMates")
        case .updateApp: String(localized: "This app needs an update")
        case .keysGone, .keysUnavailable: String(localized: "Can’t use this \(Device.name)’s keys")
        }
    }
}
