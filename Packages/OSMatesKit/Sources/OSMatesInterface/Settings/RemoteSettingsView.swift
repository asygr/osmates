import AppKit
import OSMatesApplication
import OSMatesDomain
import OSMatesPresentation
import SwiftUI

// This Mac (ADR-0150), This Network with the devices and Macs paired over it (ADR-0263, ADR-0279), the browser at the
// tailnet name with its passkeys (ADR-0174), cloud clients at its Funnel name (ADR-0194), and the tokens. Each switch
// sends only itself (ADR-0150 point 6).
public struct RemoteSettingsView: View {
    @Environment(RemoteSettingsModel.self) private var model
    @Environment(PairingModel.self) private var pairing
    @Environment(PairedDevicesModel.self) private var devices
    @Environment(KnownMacsModel.self) private var known
    @Environment(RoamingSettingsModel.self) private var roaming: RoamingSettingsModel?
    @Environment(LibraryModel.self) private var library
    @Environment(ManagedPolicyModel.self) private var policy: ManagedPolicyModel?
    @State private var isMakingToken = false
    @State private var isConnecting = false
    @State private var revoking: RemoteToken?
    @State private var isMakingKey = false
    @State private var isAddingPasskey = false
    @State private var removing: DeviceReference?
    @State private var revokingClient: CloudGrant?
    @State private var isAddingDevice = false
    @State private var isAddingMac = false

    public init() {}

    public var body: some View {
        Form {
            if let problem = model.problem {
                Section {
                    ExplanationView(Explanation(problem))
                        .accessibilityIdentifier("settings.remote.problem")
                    Button {
                        Task { await model.reload() }
                    } label: {
                        Text("Try Again", bundle: .module)
                    }
                }
            }
            thisMac
            thisNetwork
            PairedDevicesSection(devices: devices) { isAddingDevice = true }
            KnownMacsSection(
                known: known, devices: devices, roaming: roaming, connect: { isConnecting = true },
                pair: { isAddingMac = true })
            tailnetBrowser
            cloudClients
            tokens
        }
        .formStyle(.grouped)
        .sheet(isPresented: $isMakingToken, onDismiss: model.forgetCreated) {
            NewTokenSheet()
                .environment(model)
        }
        .sheet(isPresented: $isAddingPasskey, onDismiss: model.forgetInvite) {
            PasskeySheet()
                .environment(model)
        }
        .confirmationDialog(
            Text("Remove the passkey “\(removing?.name ?? "")”?", bundle: .module),
            isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
            titleVisibility: .visible
        ) {
            Button(role: .destructive) {
                if let passkey = removing {
                    Task { await model.removePasskey(passkey.id) }
                }
            } label: {
                Text("Remove", bundle: .module)
            }
        } message: {
            Text(
                "Its browsers are signed out now and get no more notifications. Add it again to sign in.",
                bundle: .module)
        }
        .sheet(isPresented: $isAddingDevice, onDismiss: addingClosed) {
            AddDeviceSheet()
                .environment(devices)
        }
        .sheet(isPresented: $isAddingMac, onDismiss: addingClosed) {
            AddDeviceSheet(isMac: true)
                .environment(devices)
        }
        // Any close, Escape among them, ends the attempt and its connection.
        .sheet(isPresented: $isConnecting, onDismiss: connectingClosed) {
            ConnectToMacSheet()
        }
        .confirmationDialog(
            Text("Make a new key for this Mac?", bundle: .module), isPresented: $isMakingKey,
            titleVisibility: .visible
        ) {
            Button(role: .destructive) {
                Task { await model.newKey() }
            } label: {
                Text("New Device Key", bundle: .module)
            }
        } message: {
            Text(
                "Every paired Mac, iPhone and iPad must pair with this Mac again, since each knows it by its current key. Agents’ sessions from other Macs end now, with their hold on machines.",
                bundle: .module)
        }
        .confirmationDialog(
            Text("Revoke the cloud client “\(revokingClient?.client.name ?? "")”?", bundle: .module),
            isPresented: Binding(get: { revokingClient != nil }, set: { if !$0 { revokingClient = nil } }),
            titleVisibility: .visible
        ) {
            Button(role: .destructive) {
                if let grant = revokingClient {
                    Task { await model.revoke(grant) }
                }
            } label: {
                Text("Revoke", bundle: .module)
            }
        } message: {
            Text(
                "Its sessions end now, with their hold on machines, and its tokens stop working. Add it again in the client to connect.",
                bundle: .module)
        }
        .confirmationDialog(
            Text("Revoke the token “\(revoking?.name ?? "")”?", bundle: .module),
            isPresented: Binding(get: { revoking != nil }, set: { if !$0 { revoking = nil } }),
            titleVisibility: .visible
        ) {
            Button(role: .destructive) {
                if let token = revoking {
                    Task { await model.revoke(token) }
                }
            } label: {
                Text("Revoke", bundle: .module)
            }
        } message: {
            Text(
                "Its clients’ sessions end now, with their hold on machines. A client needs a new token to connect again.",
                bundle: .module)
        }
        .alert(
            isPresented: Binding(get: { model.failure != nil }, set: { if !$0 { model.failure = nil } }),
            error: model.failure.map {
                RecoverableFailure(title: RemoteWords.failure($0.action), error: $0.error, performing: [])
            }
        ) { _ in
            Button(role: .cancel) {
            } label: {
                Text("OK", bundle: .module)
            }
            .keyboardShortcut(.defaultAction)
        } message: { failure in
            Text(verbatim: failure.shownSuggestion)
        }
        .modifier(DeviceFailureAlert(devices: devices))
        .task { await model.follow() }
        .task { await policy?.refresh() }
    }

    // A switch the organization turned off: osmatesd serves none of it and refuses turning it on (ADR-0195).
    private func manages(_ key: ManagedKey) -> Bool {
        policy?.manages(key) == true
    }

    private var thisMac: some View {
        Section {
            Toggle(isOn: Binding(get: { model.isLocalOn }, set: { on in Task { await model.setLocal(on) } })) {
                Text(SettingsItem.remoteThisMac.title)
                Text(
                    "MCP clients on this Mac connect with a token you make. Nothing listens on another address, so your machines and other computers can’t reach it.",
                    bundle: .module
                )
                .foregroundStyle(.primary)
            }
            .disabled(manages(.allowRemoteLocal))
            .accessibilityIdentifier("settings.remote.local")
            CopyableRow(label: Text("URL", bundle: .module), text: model.url, identifier: "settings.remote.url")
                .disabled(!model.isLocalOn)
            if model.isHelperMissing {
                Warning(Text("osmates-remoted isn’t running yet.", bundle: .module))
                    .accessibilityIdentifier("settings.remote.helperMissing")
            }
            if model.isLocalOn, !keepsMacAwake {
                Text(
                    "No running machine keeps your Mac awake, so it can sleep while no client sends requests.",
                    bundle: .module
                )
                .accessibilityIdentifier("settings.remote.mayStopForSleep")
            }
        } header: {
            Text("This Mac", bundle: .module)
        } footer: {
            if manages(.allowRemoteLocal) {
                ManagedFooter(identifier: "settings.remote.local")
            }
            Text(
                "A client sends its token as “Authorization: Bearer” and the token. Each client asks you before it uses a machine.",
                bundle: .module
            )
            .foregroundStyle(.primary)
        }
        .settingsItem(.remoteThisMac)
    }

    private var thisNetwork: some View {
        Section {
            Toggle(isOn: Binding(get: { model.isNetworkOn }, set: { on in Task { await model.setNetwork(on) } })) {
                Text(SettingsItem.remoteThisNetwork.title)
                Text(
                    "Macs, iPhones and iPads you pair with this Mac see its machines and answer its questions, on the same network or through your own VPN. Your machines can’t reach it.",
                    bundle: .module
                )
                .foregroundStyle(.primary)
            }
            .disabled(manages(.allowRemoteNetwork))
            .accessibilityIdentifier("settings.remote.network")
            if model.isNetworkOn {
                ValueRow(RemoteWords.networkState(of: model), identifier: "settings.remote.networkState") {
                    Text("Status", bundle: .module)
                }
            }
            if model.isLocalNetworkDenied {
                Warning(
                    Text(
                        "OSMates can’t use the local network, so your other Macs don’t list this one in Connect to a Mac. Turn on OSMates in System Settings > Privacy & Security > Local Network.",
                        bundle: .module)
                )
                .accessibilityIdentifier("settings.remote.localNetwork")
            }
            if let fingerprint = model.fingerprint {
                LabeledContent {
                    Text(verbatim: fingerprint.short)
                        .font(.body.monospaced())
                        .foregroundStyle(.primary)
                        .textSelection(.enabled)
                        .accessibilityIdentifier("settings.remote.fingerprint")
                } label: {
                    Text("This Mac’s Key", bundle: .module)
                }
            }
            // Also from a dial with This Network off: the keychain asks again after a rebuild.
            if let problem = model.keyProblem {
                Warning(Text(verbatim: RemoteWords.keyAdvice(problem)))
                    .accessibilityIdentifier("settings.remote.keyProblem")
                HStack {
                    if model.isAskingForKey {
                        ProgressView()
                            .controlSize(.small)
                            .accessibilityLabel(Text("Reading the Key", bundle: .module))
                    }
                    Spacer()
                    if model.offersNewKey {
                        Button {
                            isMakingKey = true
                        } label: {
                            Text("New Device Key…", bundle: .module)
                        }
                        .accessibilityIdentifier("settings.remote.newKey")
                    }
                    if model.offersAllow {
                        Button {
                            Task { await model.allowKey() }
                        } label: {
                            Text("Allow…", bundle: .module)
                        }
                        .accessibilityIdentifier("settings.remote.allowKey")
                    }
                }
                .disabled(model.isAskingForKey)
            }
        } header: {
            Text("This Network", bundle: .module)
        } footer: {
            if manages(.allowRemoteNetwork) {
                ManagedFooter(identifier: "settings.remote.network")
            }
            Text("macOS asks once whether OSMates may use the local network.", bundle: .module)
                .foregroundStyle(.primary)
        }
        .settingsItem(.remoteThisNetwork)
    }

    private var tailnetBrowser: some View {
        Section {
            Toggle(isOn: Binding(get: { model.isTailnetOn }, set: { on in Task { await model.setTailnet(on) } })) {
                Text(SettingsItem.tailnetBrowser.title)
                Text(
                    "A phone or computer in your Tailscale tailnet opens this Mac’s tailnet name, signs in with a passkey, views and drives the machines and answers questions. The tailnet must issue HTTPS certificates.",
                    bundle: .module
                )
                .foregroundStyle(.primary)
            }
            .disabled(manages(.allowRemoteTailnet))
            .accessibilityIdentifier("settings.remote.tailnet")
            if model.isTailnetOn {
                ValueRow(RemoteWords.tailnetState(model.tailnet), identifier: "settings.remote.tailnetState") {
                    Text("Status", bundle: .module)
                }
                if let url = model.tailnet.url {
                    CopyableRow(
                        label: Text("Address", bundle: .module), text: url, identifier: "settings.remote.tailnetURL")
                }
            }
            ForEach(model.devices.passkeys) { passkey in
                LabeledContent {
                    Button {
                        removing = DeviceReference(id: passkey.id, name: passkey.name, fingerprint: passkey.fingerprint)
                    } label: {
                        Text("Remove…", bundle: .module)
                    }
                    .accessibilityLabel(Text(verbatim: RemoteWords.remove(passkey.name)))
                } label: {
                    Text(verbatim: passkey.name)
                    Text(verbatim: RemoteWords.passkey(passkey))
                        .foregroundStyle(.primary)
                }
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("settings.remote.passkey.\(passkey.id)")
            }
            ButtonRow(alignment: .trailing) {
                Button {
                    Task {
                        if await model.invitePasskey() {
                            isAddingPasskey = true
                        }
                    }
                } label: {
                    Text("Add a Passkey…", bundle: .module)
                }
                .disabled(!model.canAddPasskey)
                .help(Text("Show a link that adds a passkey on your phone or computer", bundle: .module))
                .accessibilityIdentifier("settings.remote.addPasskey")
            }
        } header: {
            Text("Tailnet Browser", bundle: .module)
        } footer: {
            if manages(.allowRemoteTailnet) {
                ManagedFooter(identifier: "settings.remote.tailnet")
            }
            Text(
                "Turning this on gets a certificate from Tailscale for this Mac’s tailnet name, which puts the name in public certificate logs.",
                bundle: .module
            )
            .foregroundStyle(.primary)
        }
        .settingsItem(.tailnetBrowser)
    }

    private var cloudClients: some View {
        Section {
            Toggle(isOn: Binding(get: { model.isCloudOn }, set: { on in Task { await model.setCloudClients(on) } })) {
                Text(SettingsItem.cloudClients.title)
                Text(
                    "MCP clients on the web reach this Mac through your Tailscale Funnel. Each one asks you to sign in with a passkey on the tailnet page, then to allow it here.",
                    bundle: .module
                )
                .foregroundStyle(.primary)
            }
            .disabled((!model.isCloudOn && !model.canTurnCloudOn) || manages(.allowRemoteCloudClients))
            .accessibilityIdentifier("settings.remote.cloudClients")
            if model.isCloudOn {
                ValueRow(RemoteWords.cloudState(model.cloud), identifier: "settings.remote.cloudState") {
                    Text("Status", bundle: .module)
                }
                if let url = model.cloud.url {
                    CopyableRow(
                        label: Text("Connector URL", bundle: .module), text: url,
                        identifier: "settings.remote.cloudURL")
                }
            }
            ForEach(model.grants) { grant in
                LabeledContent {
                    Button {
                        revokingClient = grant
                    } label: {
                        Text("Revoke…", bundle: .module)
                    }
                    .accessibilityLabel(Text(verbatim: RemoteWords.revoke(grant)))
                    .accessibilityIdentifier("settings.remote.revokeClient.\(grant.id)")
                } label: {
                    Text(verbatim: grant.client.name)
                    Text(verbatim: RemoteWords.grant(grant, sessions: model.connections(of: grant).count))
                        .foregroundStyle(.primary)
                }
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("settings.remote.client.\(grant.id)")
            }
        } header: {
            Text("Cloud Clients", bundle: .module)
        } footer: {
            if manages(.allowRemoteCloudClients) || manages(.allowRemoteTailnet) {
                ManagedFooter(identifier: "settings.remote.cloudClients")
            }
            Text(
                "Turning this on adds a funnel from port \(String(CloudListener.funnelPort)) of this Mac’s tailnet name to OSMates, which anyone on the internet can reach. Turning it off removes that funnel. It needs the tailnet browser and Funnel in your tailnet’s access controls.",
                bundle: .module
            )
            .foregroundStyle(.primary)
        }
        .settingsItem(.cloudClients)
    }

    private var tokens: some View {
        Section {
            if model.tokens.isEmpty {
                Text("No token yet.", bundle: .module)
            }
            ForEach(model.tokens) { token in
                LabeledContent {
                    Button {
                        revoking = token
                    } label: {
                        Text("Revoke…", bundle: .module)
                    }
                    .accessibilityLabel(Text(verbatim: RemoteWords.revoke(token)))
                    .accessibilityIdentifier("settings.remote.revoke.\(token.id)")
                } label: {
                    Text(verbatim: token.name)
                    Text(verbatim: RemoteWords.token(token, sessions: model.connections(of: token).count))
                        .foregroundStyle(.primary)
                }
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("settings.remote.token.\(token.id)")
            }
            HStack {
                Spacer()
                Button {
                    isMakingToken = true
                } label: {
                    Text("New Token…", bundle: .module)
                }
                .accessibilityIdentifier("settings.remote.newToken")
            }
        } header: {
            Text(SettingsItem.remoteTokens.title)
        }
        .settingsItem(.remoteTokens)
    }

    // A machine set to keep the Mac awake runs (ADR-0150 point 10).
    private var keepsMacAwake: Bool {
        library.items.contains { item in
            guard case .running = item.state else { return false }
            return item.configuration?.keepsMacAwake == true
        }
    }

    private func addingClosed() {
        Task { await devices.endAdding() }
    }

    private func connectingClosed() {
        pairing.leave()
    }
}

@MainActor
func copyToPasteboard(_ text: String) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(text, forType: .string)
}
