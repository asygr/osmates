import OSMatesDomain
import OSMatesPresentation
import SwiftUI

// The Mac's NAT, connections of the Mac's own, or a shared or host-only network machines join by name; the MAC address
// stays (ADR-0010, ADR-0148, ADR-0300).
struct NetworkPane: View {
    let model: MachineSettingsModel
    @Environment(ManagedPolicyModel.self) private var policy: ManagedPolicyModel?
    @State private var newNetwork: NetworkSpec.Mode?
    @State private var addsDestination = false
    @State private var forward: ForwardSubject?
    @State private var changesProxy = false

    var body: some View {
        Form {
            Section {
                connection
                    .disabled(!model.isHardwareEditable)
                NetworkAccessRows(model: model, addsDestination: $addsDestination)
            } footer: {
                VStack(alignment: .leading, spacing: 6) {
                    reach
                    NetworkAccessFooter(model: model)
                }
                .foregroundStyle(.primary)
            }
            Section {
                if let address = model.configuration?.network?.macAddress {
                    LabeledContent {
                        Text(verbatim: address.description)
                            .foregroundStyle(.primary)
                            .textSelection(.enabled)
                    } label: {
                        Text("MAC Address", bundle: .module)
                    }
                }
                LabeledContent {
                    if let addresses = model.info?.agent?.guest?.addresses, !addresses.isEmpty {
                        Text(verbatim: addresses.map(\.address).joined(separator: ", "))
                            .foregroundStyle(.primary)
                            .textSelection(.enabled)
                    } else if model.isRunning {
                        Text("None yet", bundle: .module)
                            .foregroundStyle(.primary)
                    } else {
                        Text("Shown while it runs", bundle: .module)
                            .foregroundStyle(.primary)
                    }
                } label: {
                    Text("Addresses", bundle: .module)
                }
                .accessibilityIdentifier("settings.addresses")
            } header: {
                Text(MachineSettingsItem.identity.title)
            }
            .settingsItem(.identity)
            if model.offersForwards {
                PortForwardsSection(model: model, subject: $forward)
                ListeningPortsSection(model: model, subject: $forward)
            }
        }
        .formStyle(.grouped)
        .sheet(isPresented: Binding(get: { newNetwork != nil }, set: { if !$0 { newNetwork = nil } })) {
            if let newNetwork {
                NewNetworkSheet(model: model, mode: newNetwork)
            }
        }
        .sheet(isPresented: $changesProxy) {
            ProxySheet(model: model)
        }
        .sheet(isPresented: $addsDestination) {
            AddDestinationSheet(model: model)
        }
        .sheet(item: $forward) { subject in
            ForwardSheet(model: model, subject: subject)
        }
        .task { await policy?.refresh() }
        // On the form: a section can hand its modifiers to each row.
        .task(id: model.readsListeningPorts) { await model.followListeningPorts() }
    }

    @ViewBuilder private var connection: some View {
        Picker(
            selection: Binding(
                get: { model.networkKind },
                set: { kind in Task { await model.setNetwork(kind) } })
        ) {
            Text("Shared with the Mac", bundle: .module)
                .tag(MachineSettingsModel.NetworkKind.nat)
            Text("VPN Compatible", bundle: .module)
                .tag(MachineSettingsModel.NetworkKind.vpnCompatible)
            Text("Shared Network", bundle: .module)
                .tag(MachineSettingsModel.NetworkKind.named(.shared))
            Text("Host-Only Network", bundle: .module)
                .tag(MachineSettingsModel.NetworkKind.named(.hostOnly))
        } label: {
            Text(MachineSettingsItem.connection.title)
        }
        .pickerStyle(.menu)
        .accessibilityIdentifier("settings.network")
        .settingsItem(.connection)
        if let network = model.network.network {
            LabeledContent {
                HStack {
                    Picker(
                        selection: Binding(
                            get: { network.name },
                            set: { name in
                                Task { await model.setNetwork(NetworkChoice(network.mode, name: name)) }
                            })
                    ) {
                        ForEach(model.knownNetworks(network.mode), id: \.self) { name in
                            Text(verbatim: name).tag(name)
                        }
                    } label: {
                        Text("Name", bundle: .module)
                    }
                    .labelsHidden()
                    .accessibilityIdentifier("settings.network.name")
                    Button {
                        newNetwork = network.mode
                    } label: {
                        Text("New Network…", bundle: .module)
                    }
                    .accessibilityIdentifier("settings.network.new")
                }
            } label: {
                Text("Name", bundle: .module)
            }
            .settingsItem(member: .connection)
        }
        SettingProblem(model.error(of: .network))
        if model.networkKind == .vpnCompatible {
            LabeledContent {
                HStack {
                    if let proxy = model.proxy {
                        Text(verbatim: "\(proxy.kind.title), \(proxy.endpoint)")
                            .foregroundStyle(.primary)
                            .textSelection(.enabled)
                    } else {
                        Text("None", bundle: .module)
                            .foregroundStyle(.primary)
                    }
                    Button {
                        changesProxy = true
                    } label: {
                        Text("Change…", bundle: .module)
                    }
                    .accessibilityLabel(Text("Change Proxy", bundle: .module))
                    .accessibilityIdentifier("settings.proxy.change")
                }
            } label: {
                Text(MachineSettingsItem.proxy.title)
            }
            .settingsItem(.proxy)
        }
    }

    @ViewBuilder private var reach: some View {
        Text(verbatim: MachineSettingsWords.reach(of: model.networkKind))
        if model.network.network != nil {
            Text(verbatim: MachineSettingsWords.namedNetworkRestarts)
        }
        if let waits = MachineSettingsWords.networkWaits(model) {
            Text(verbatim: waits)
                .accessibilityIdentifier("settings.networkWaits")
        }
    }
}

// A name for a network of the kind picked, which osmatesd makes at the machine's next start; a blank or unusable
// name says why and leaves the sheet open.
struct NewNetworkSheet: View {
    let model: MachineSettingsModel
    let mode: NetworkSpec.Mode
    @State var text = ""
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let check = model.checkNetworkName(text, mode: mode)
        Form {
            Section {
                TextField(text: $text) {
                    Text("Name", bundle: .module)
                }
                .accessibilityIdentifier("settings.network.newName")
                .onSubmit { create(check) }
                if case .taken(let mode) = check {
                    Label {
                        Text(verbatim: MachineSettingsWords.networkNameTaken(by: mode))
                    } icon: {
                        Image(systemName: "xmark.octagon.fill")
                            .symbolRenderingMode(.multicolor)
                            .accessibilityHidden(true)
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("settings.network.newNameProblem")
                }
            } header: {
                Text(verbatim: MachineSettingsWords.newNetwork(mode))
            } footer: {
                Text(verbatim: MachineSettingsWords.reach(of: .named(mode)))
                    .foregroundStyle(.primary)
            }
        }
        .formStyle(.grouped)
        .frame(minWidth: 320, idealWidth: 380)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button {
                    dismiss()
                } label: {
                    Text("Cancel", bundle: .module)
                }
            }
            ToolbarItem(placement: .confirmationAction) {
                Button {
                    create(check)
                } label: {
                    Text("Create", bundle: .module)
                }
                .disabled(!check.isName)
            }
        }
    }

    private func create(_ check: MachineSettingsModel.NetworkNameCheck) {
        guard case .name(let name) = check else { return }
        dismiss()
        Task { await model.setNetwork(NetworkChoice(mode, name: name)) }
    }
}

extension MachineSettingsModel.NetworkNameCheck {
    var isName: Bool {
        if case .name = self { true } else { false }
    }
}
