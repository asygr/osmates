import OSMatesApplication
import OSMatesDomain
import OSMatesPresentation
import SwiftUI

// This Mac's stores with their tiers and fingerprints, the approved Macs and the requests to join with their keys, and
// the checkpoint at shutdown (ADR-0260 point 23). Adding a store, joining and approving need Pro; testing, removing
// and the toggle never do (point 20).
public struct RoamingSettingsView: View {
    @Environment(RoamingSettingsModel.self) private var model
    @Environment(AccountModel.self) private var account: AccountModel?
    @Environment(\.openURL) private var openURL
    @Environment(SettingsNavigation.self) private var navigation: SettingsNavigation?
    @Environment(\.openWindow) private var openWindow
    @Environment(SoftwareUpdater.self) private var updater: SoftwareUpdater?
    @State private var adding: AddStoreModel?
    @State private var approving: Approval?
    @State private var keySheet: StoreKeySheet.Purpose?
    @State private var replacingAccessKey: String?
    // Kept once the dialog closes, so that its title doesn't empty as it goes.
    @State private var removingMac: Approval?
    @State private var isRemovingMac = false
    @State private var removingStore: String?
    @State private var isRemovingStore = false

    struct Approval: Identifiable {
        let store: String
        let device: RoamingDevice
        let storeFingerprint: DeviceFingerprint

        var id: String { store + "/" + device.device }
    }

    public init() {}

    public var body: some View {
        Form {
            if let problem = model.problem {
                Section {
                    ExplanationView(RoamingRecovery.explanation(problem), perform: perform)
                        .accessibilityIdentifier("settings.roaming.problem")
                    Button(String(localized: "Try Again", bundle: .module)) { Task { await model.reload() } }
                }
            }
            if let stores = model.stores {
                if stores.isEmpty {
                    empty
                } else {
                    ForEach(Array(stores.enumerated()), id: \.element.id) { index, store in
                        storeSection(store, isFirst: index == 0)
                    }
                    addStore
                }
                // Settings search finds it with no store too.
                checkpointAtShutdown
            } else if model.problem == nil {
                WaitingLine(String(localized: "Reading your stores…", bundle: .module))
            }
        }
        .formStyle(.grouped)
        .task { await model.reload() }
        .onDisappear { model.close() }
        .sheet(item: $adding) {
            AddStoreSheet(model: $0)
                .environment(model)
        }
        .sheet(item: $approving) { approval in
            ApproveMacSheet(approval: approval)
                .environment(model)
        }
        .sheet(item: $keySheet) { purpose in
            StoreKeySheet(purpose: purpose)
                .environment(model)
        }
        .sheet(item: Binding(get: { replacingAccessKey.map(StoreName.init) }, set: { replacingAccessKey = $0?.id })) {
            AccessKeySheet(store: $0.id)
                .environment(model)
        }
        .confirmationDialog(
            Text("Remove “\(removingMac.map(Self.name) ?? "")” from “\(removingMac?.store ?? "")”?", bundle: .module),
            isPresented: $isRemovingMac, titleVisibility: .visible, presenting: removingMac
        ) { removal in
            Button(role: .destructive) {
                Task { await model.remove(removal.device, from: removal.store) }
            } label: {
                Text("Remove", bundle: .module)
            }
        } message: { _ in
            Text(
                "Delete its access key at your storage provider first. With it, a removed Mac can still read and delete the store’s objects.",
                bundle: .module)
        }
        .confirmationDialog(
            Text("Remove “\(removingStore ?? "")” from this Mac?", bundle: .module),
            isPresented: $isRemovingStore, titleVisibility: .visible, presenting: removingStore
        ) { store in
            Button(role: .destructive) {
                Task { await model.removeStore(store) }
            } label: {
                Text("Remove", bundle: .module)
            }
        } message: { _ in
            Text("Its objects stay at the provider, and its other Macs keep using it.", bundle: .module)
        }
        .alert(
            isPresented: Binding(get: { model.failure != nil }, set: { if !$0 { model.failure = nil } }),
            error: model.failure.map {
                RecoverableFailure(
                    title: RoamingWords.failure($0), error: $0.error, performing: RoamingRecovery.performed)
            }
        ) { failure in
            Button(role: .cancel) {
            } label: {
                Text("OK", bundle: .module)
            }
            .keyboardShortcut(.defaultAction)
            ForEach(failure.actions, id: \.self) { action in
                Button(action.title()) { perform(action) }
            }
        } message: { failure in
            Text(verbatim: failure.recoverySuggestion ?? "")
        }
        .alert(
            Text("Some machines keep their recovery key", bundle: .module),
            isPresented: Binding(
                get: { !isShowingSheet && !model.notResealed.isEmpty }, set: { if !$0 { model.notResealed = [] } })
        ) {
            Button(role: .cancel) {
            } label: {
                Text("OK", bundle: .module)
            }
        } message: {
            Text(
                "The TPM key of \(model.notResealed.formatted(.list(type: .and))) keeps the recovery key it had: this Mac couldn’t open or write it.",
                bundle: .module)
        }
    }

    // An alert of the pane would wait behind its sheet: one that stays open says its own.
    private var isShowingSheet: Bool {
        adding != nil || approving != nil || keySheet != nil || replacingAccessKey != nil
    }

    private var requirement: EditionRequirement? {
        account?.requirement(for: .machineRoaming, isOn: false)
    }

    private func perform(_ action: RecoveryAction) {
        RoamingRecovery.perform(
            action, openURL: openURL, settings: navigation, openWindow: openWindow, updater: updater)
    }

    private var empty: some View {
        Section {
            ContentUnavailableView {
                Label(
                    String(localized: "Move Machines Between Your Macs", bundle: .module),
                    systemImage: SettingsPane.roaming.symbolName)
            } description: {
                Text(
                    "Add an S3 bucket as a store. A machine then moves to any Mac of the store, one Mac at a time.",
                    bundle: .module)
            } actions: {
                Button(String(localized: "Add Store…", bundle: .module)) { adding = AddStoreModel(settings: model) }
                    .buttonStyle(.glassProminent)
                    .controlSize(.extraLarge)
                    .disabled(requirement != nil)
                    .accessibilityIdentifier("settings.roaming.addStore")
                if let requirement {
                    EditionRequirementView(requirement, identifier: "settings.roaming")
                }
            }
        }
        .settingsItem(.roamingStores)
    }

    @ViewBuilder private func storeSection(_ store: RoamingSettingsModel.Store, isFirst: Bool) -> some View {
        let summary = store.summary
        let section = Section {
            ReadableRow(Text("Provider", bundle: .module)) {
                Text(verbatim: RoamingWords.tier(summary.tier, tested: true))
            }
            LabeledContent {
                Text(verbatim: RoamingWords.location(summary.location))
                    .monospaced()
                    .foregroundStyle(.primary)
                    .textSelection(.enabled)
            } label: {
                Text("Location", bundle: .module)
                Text(verbatim: summary.location.endpoint.absoluteString)
                    .foregroundStyle(.primary)
            }
            if let fingerprint = summary.fingerprint {
                fingerprintRow(fingerprint)
            }
            if let joining = store.joining {
                join(store, joining, in: summary.name)
            }
            if let problem = store.problem.map({ RoamingRecovery.explanation($0) }) ?? store.devices?.problem
                ?? store.waitingProblem
            {
                ExplanationView(problem, perform: perform)
                    .accessibilityIdentifier("settings.roaming.\(summary.name).problem")
            }
            if model.passed == summary.name {
                Label {
                    Text(
                        "“\(summary.name)” passed: it refuses a second create of one object, and isn’t public.",
                        bundle: .module)
                } icon: {
                    Image(systemName: "checkmark.circle.fill")
                        .symbolRenderingMode(.multicolor)
                        .accessibilityHidden(true)
                }
                .accessibilityIdentifier("settings.roaming.\(summary.name).passed")
            }
            ButtonRow(alignment: .trailing) {
                Button(String(localized: "Test Store", bundle: .module)) { Task { await model.test(summary.name) } }
                    .accessibilityLabel(Text("Test “\(summary.name)”", bundle: .module))
                    .accessibilityIdentifier("settings.roaming.\(summary.name).test")
                Button(String(localized: "Replace Access Key…", bundle: .module)) { replacingAccessKey = summary.name }
                    .accessibilityLabel(Text("Replace the access key of “\(summary.name)”…", bundle: .module))
                if summary.joined {
                    Button(String(localized: "Replace Recovery Key…", bundle: .module)) {
                        keySheet = .replace(store: summary.name)
                    }
                    .accessibilityLabel(Text("Replace the recovery key of “\(summary.name)”…", bundle: .module))
                }
                Button(String(localized: "Remove Store…", bundle: .module)) {
                    removingStore = summary.name
                    isRemovingStore = true
                }
                .accessibilityLabel(Text("Remove “\(summary.name)”…", bundle: .module))
                .accessibilityIdentifier("settings.roaming.\(summary.name).remove")
            }
        } header: {
            Text(verbatim: summary.name)
        }
        if isFirst {
            section.settingsItem(.roamingStores)
        } else {
            section.settingsItem(member: .roamingStores)
        }
        if let devices = store.devices {
            let macs = Section {
                macs(devices)
            } header: {
                Text("Macs of “\(summary.name)”", bundle: .module)
            }
            if isFirst {
                macs.settingsItem(.roamingMacs)
            } else {
                macs.settingsItem(member: .roamingMacs)
            }
        }
    }

    private func fingerprintRow(_ fingerprint: DeviceFingerprint) -> some View {
        LabeledContent {
            Text(verbatim: fingerprint.short)
                .monospaced()
                .foregroundStyle(.primary)
                .textSelection(.enabled)
                .accessibilityValue(Text(verbatim: RoamingWords.spelled(fingerprint)))
        } label: {
            Text("Fingerprint", bundle: .module)
            Text("Each Mac of the store shows the same.", bundle: .module)
                .foregroundStyle(.primary)
        }
    }

    @ViewBuilder private func macs(_ devices: RoamingDevices) -> some View {
        ForEach(devices.macs, id: \.device) { mac in
            LabeledContent {
                if mac.device != devices.thisMac {
                    Button(String(localized: "Remove…", bundle: .module)) {
                        removingMac = Approval(store: devices.store, device: mac, storeFingerprint: devices.fingerprint)
                        isRemovingMac = true
                    }
                    .accessibilityLabel(Text(verbatim: RemoteWords.remove(Self.name(mac))))
                }
            } label: {
                Text(verbatim: Self.name(mac))
                Text(
                    verbatim: mac.device == devices.thisMac
                        ? String(localized: "\(RemoteWords.key(mac.fingerprint)), this Mac", bundle: .module)
                        : RemoteWords.key(mac.fingerprint)
                )
                .foregroundStyle(.primary)
            }
            .accessibilityIdentifier("settings.roaming.\(devices.store).mac.\(mac.device)")
        }
        ForEach(devices.requests, id: \.device) { request in
            LabeledContent {
                Button(String(localized: "Approve…", bundle: .module)) {
                    approving = Approval(store: devices.store, device: request, storeFingerprint: devices.fingerprint)
                }
                .disabled(requirement != nil)
                .accessibilityLabel(Text("Approve “\(Self.name(request))”…", bundle: .module))
                .accessibilityIdentifier("settings.roaming.\(devices.store).approve.\(request.device)")
            } label: {
                Text("Asks to Join: \(Self.name(request))", bundle: .module)
                Text(verbatim: RemoteWords.key(request.fingerprint))
                    .foregroundStyle(.primary)
            }
        }
        if !devices.requests.isEmpty, let requirement {
            EditionRequirementView(requirement, identifier: "settings.roaming.\(devices.store)")
        }
    }

    // A store this Mac hasn't joined: Ask to Join, or the keys both Macs show once the store's request of this Mac was
    // read, and Join with Recovery Key….
    @ViewBuilder private func join(
        _ waiting: RoamingSettingsModel.Store, _ joining: RoamingSettingsModel.Store.Joining, in store: String
    ) -> some View {
        LabeledContent {
            EmptyView()
        } label: {
            switch joining {
            case .notAsked:
                Text("Not Joined", bundle: .module)
                Text(
                    "This store has Macs already. One of them approves this Mac, or you join with the store’s recovery key.",
                    bundle: .module
                )
                .foregroundStyle(.primary)
            case .waiting:
                Text("Waiting for Approval", bundle: .module)
                // The store's problem, said under the row, comes before the keys of a roster it may no longer have.
                if let request = waiting.request, waiting.waitingProblem == nil {
                    Text(
                        "On a Mac of the store, approve this Mac. Both show this Mac’s key \(request.thisMac.fingerprint.short) and the store’s \(request.storeFingerprint.short).",
                        bundle: .module
                    )
                    .foregroundStyle(.primary)
                } else if waiting.problem == nil, waiting.waitingProblem == nil {
                    Text("This Mac’s request isn’t in the store. Check Again sends it again.", bundle: .module)
                        .foregroundStyle(.primary)
                }
            }
        }
        .accessibilityIdentifier("settings.roaming.\(store).\(joining == .waiting ? "waiting" : "notJoined")")
        ButtonRow(alignment: .trailing) {
            switch joining {
            case .notAsked:
                Button(String(localized: "Ask to Join", bundle: .module)) { Task { await model.askToJoin(store) } }
                    .disabled(requirement != nil)
                    .accessibilityLabel(Text("Ask to join “\(store)”", bundle: .module))
                    .accessibilityIdentifier("settings.roaming.\(store).askToJoin")
            case .waiting:
                Button(String(localized: "Check Again", bundle: .module)) { Task { await model.checkJoin(store) } }
                    .disabled(requirement != nil)
                    .accessibilityLabel(Text("Check again whether “\(store)” approved this Mac", bundle: .module))
            }
            Button(String(localized: "Join with Recovery Key…", bundle: .module)) { keySheet = .join(store: store) }
                .disabled(requirement != nil)
                .accessibilityLabel(Text("Join “\(store)” with its recovery key…", bundle: .module))
        }
        if let requirement {
            EditionRequirementView(requirement, identifier: "settings.roaming.\(store)")
        }
    }

    private var addStore: some View {
        Section {
            ButtonRow(alignment: .trailing) {
                Button(String(localized: "Add Store…", bundle: .module)) { adding = AddStoreModel(settings: model) }
                    .disabled(requirement != nil)
                    .accessibilityIdentifier("settings.roaming.addStore")
            }
            if let requirement {
                EditionRequirementView(requirement, identifier: "settings.roaming")
            }
        }
    }

    private var checkpointAtShutdown: some View {
        Section {
            Toggle(
                isOn: Binding(
                    get: { model.checkpointsAtShutdown ?? false },
                    set: { on in Task { await model.setCheckpointsAtShutdown(on) } })
            ) {
                Text(SettingsItem.checkpointAtShutdown.title)
                Text(
                    "When a roaming machine shuts down on this Mac, OSMates sends what changed to its store. Another Mac can then take it from there.",
                    bundle: .module
                )
                .foregroundStyle(.primary)
            }
            .disabled(model.checkpointsAtShutdown == nil)
            .accessibilityIdentifier("settings.roaming.checkpointAtShutdown")
            .settingsItem(.checkpointAtShutdown)
        }
    }

    static func name(_ device: RoamingDevice) -> String {
        device.name ?? String(localized: "Unknown Mac", bundle: .module)
    }

    static func name(_ approval: Approval) -> String {
        name(approval.device)
    }

    private struct StoreName: Identifiable {
        let id: String
    }
}

// The words Settings > Roaming and its sheets share.
enum RoamingWords {
    // A provider that doesn't document conditional writes has the probe alone for them: evidence, not a promise
    // (ADR-0260 point 4).
    static func tier(_ tier: RoamingTier, tested: Bool) -> String {
        switch (tier.kind, tier.provider, tested) {
        case (.documented, let provider?, _):
            String(localized: "\(provider.title), which documents conditional writes", bundle: .module)
        case (_, let provider?, true):
            String(
                localized: "\(provider.title), which doesn’t document conditional writes. The store passed the test.",
                bundle: .module)
        case (_, nil, true):
            String(
                localized: "A provider that doesn’t document conditional writes. The store passed the test.",
                bundle: .module)
        case (_, _, false):
            String(
                localized: """
                    Its provider doesn’t document conditional writes, so OSMates tests them before it keeps the store.
                    """, bundle: .module)
        }
    }

    static func location(_ location: RoamingStoreLocation) -> String {
        location.prefix.isEmpty ? location.bucket : "\(location.bucket)/\(location.prefix)"
    }

    // Four groups that VoiceOver spells one character at a time.
    static func spelled(_ fingerprint: DeviceFingerprint) -> String {
        fingerprint.short.split(separator: " ").map { $0.map(String.init).joined(separator: " ") }
            .joined(separator: ", ")
    }

    static func failure(_ failure: RoamingSettingsModel.Failure) -> String {
        let store = failure.store ?? ""
        return switch failure.action {
        case .test: String(localized: "“\(store)” didn’t pass the test", bundle: .module)
        case .approve: String(localized: "The Mac could not be approved", bundle: .module)
        case .removeMac: String(localized: "The Mac could not be removed", bundle: .module)
        case .removeStore: String(localized: "“\(store)” could not be removed", bundle: .module)
        case .askToJoin: String(localized: "This Mac could not ask to join “\(store)”", bundle: .module)
        case .checkJoin: String(localized: "This Mac’s request could not be read", bundle: .module)
        case .checkpointAtShutdown: String(localized: "Roaming could not change", bundle: .module)
        }
    }
}
