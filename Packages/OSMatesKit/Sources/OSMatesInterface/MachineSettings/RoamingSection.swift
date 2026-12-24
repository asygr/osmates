import OSMatesApplication
import OSMatesDomain
import OSMatesPresentation
import SwiftUI

// Roam Through… for a machine that doesn't roam; for one that does, its store, where it is, osmatesd's problem with it,
// and Stop Roaming…, also on this Mac alone when its store is out of reach. Each runs as a roam job, which the library
// shows (ADR-0260 points 22 and 23). Starting to roam needs Pro; stopping never does (point 20).
struct RoamingSection: View {
    @Environment(LibraryModel.self) private var library: LibraryModel?
    @Environment(RoamingSettingsModel.self) private var settings: RoamingSettingsModel?
    @Environment(AccountModel.self) private var account: AccountModel?
    @Environment(SettingsNavigation.self) private var settingsNavigation: SettingsNavigation?
    @Environment(\.openWindow) private var openWindow
    @Environment(SoftwareUpdater.self) private var updater: SoftwareUpdater?
    @Environment(\.openURL) private var openURL
    let model: MachineSettingsModel
    let configuration: MachineDetails
    let host: MachineSettingsHost
    @State private var isChoosingStore = false
    @State private var stopping: Bool?

    // Only a Windows or Linux machine roams, and never a template or a throwaway machine.
    static func isShown(for configuration: MachineDetails) -> Bool {
        configuration.roaming != nil
            || (!configuration.isTemplate && !configuration.isEphemeral
                && [.windows, .linux].contains(configuration.operatingSystem))
    }

    private var entry: LibraryEntry? {
        library?.items.first { $0.id == configuration.id }
    }

    private var place: RoamingPlace? {
        RoamingPlace(configuration.roaming, status: configuration.roamingStatus)
    }

    private var isBusy: Bool {
        entry?.roam != nil
    }

    var body: some View {
        Section {
            if let roaming = configuration.roaming {
                ReadableRow(Text("Store", bundle: .module)) {
                    Text(verbatim: roaming.store)
                }
                ReadableRow(Text("Where", bundle: .module)) {
                    Text(verbatim: place.map(MachineStatus.Phase.title(of:)) ?? "")
                }
                ButtonRow(alignment: .trailing) {
                    StopRoamingButtons(stopping: $stopping, isEnabled: canStop, identifier: "settings.roaming")
                }
            } else {
                LabeledContent {
                    Button(String(localized: "Roam Through…", bundle: .module)) { isChoosingStore = true }
                        .disabled(entry == nil || isBusy || requirement != nil)
                        .accessibilityIdentifier("settings.roaming.roam")
                } label: {
                    Text("Roaming", bundle: .module)
                    Text("Off", bundle: .module)
                        .foregroundStyle(.primary)
                }
                if let requirement {
                    EditionRequirementView(requirement, identifier: "settings.roaming")
                }
            }
            if let roam = entry?.roam {
                ProgressView(value: roam.fraction) {
                    Text(verbatim: roam.title)
                } currentValueLabel: {
                    Text(verbatim: roam.activity?.text(in: .app).description ?? "")
                }
                .accessibilityIdentifier("settings.roaming.job")
            }
            if !isBusy, let problem = model.roamingProblem {
                ExplanationView(RoamingRecovery.explanation(problem, performing: Self.performed), perform: perform)
                    .accessibilityIdentifier("settings.roaming.problem")
            }
        } header: {
            Text(MachineSettingsItem.roaming.title)
        } footer: {
            Text(
                String(
                    localized:
                        "A machine that roams sends checkpoints to a store, and any Mac of the store can move it. One Mac runs it at a time.",
                    bundle: .module)
            )
            .foregroundStyle(.primary)
        }
        .settingsItem(.roaming)
        .sheet(isPresented: $isChoosingStore) {
            RoamThroughSheet(machine: configuration.name) { store in
                guard let entry, let library else { return }
                Task { model.roamingFailure = await library.roam(entry, through: store) }
            } openSettings: {
                SettingsNavigation.show(.roaming, in: settingsNavigation, with: openWindow)
            }
            .environment(settings)
        }
        .stopRoamingDialog($stopping, machine: configuration.name, store: configuration.roaming?.store ?? "") {
            guard let entry, let library else { return }
            let local = $0
            Task { model.roamingFailure = await library.stopRoaming(entry, local: local) }
        }
    }

    // Only where the disks are the machine's, with no job of it under way.
    private var canStop: Bool {
        entry != nil && !isBusy && place?.stopsRoaming == true
    }

    private static let performed = RoamingRecovery.performed.union([.roamingSettings, .roam, .authorize])

    private func perform(_ action: RecoveryAction) {
        if case .roam(_, let store) = action {
            guard let entry, let library else { return }
            Task { model.roamingFailure = await library.roam(entry, through: store) }
            return
        }
        if case .authorize(_, let authorization) = action {
            return host.authorizeTPM(configuration.id, authorization)
        }
        RoamingRecovery.perform(
            action, openURL: openURL, settings: settingsNavigation, openWindow: openWindow, updater: updater)
    }

    private var requirement: EditionRequirement? {
        account?.requirement(for: .machineRoaming, isOn: false)
    }
}

// The joined stores to send the machine's first checkpoint to.
private struct RoamThroughSheet: View {
    @Environment(RoamingSettingsModel.self) private var settings: RoamingSettingsModel?
    @Environment(\.dismiss) private var dismiss
    let machine: String
    let roam: (String) -> Void
    let openSettings: () -> Void
    @State private var store: String?

    private var stores: [String] {
        (settings?.stores ?? []).filter(\.summary.joined).map(\.id)
    }

    var body: some View {
        SheetPage(width: SheetWidth.narrow) {
            PageTitle(
                title: String(localized: "Roam “\(machine)” Through a Store", bundle: .module),
                lead: String(
                    localized:
                        "OSMates sends its first checkpoint, the whole machine, to the store. It stays on this Mac.",
                    bundle: .module),
                font: .title2)
            if settings?.stores == nil {
                WaitingLine(String(localized: "Reading your stores…", bundle: .module))
            } else if stores.isEmpty {
                Text("Add a store in Settings > Roaming first.", bundle: .module)
                Button(RecoveryAction.roamingSettings(store: nil).title()) {
                    dismiss()
                    openSettings()
                }
            } else {
                Form {
                    Picker(selection: $store) {
                        ForEach(stores, id: \.self) { name in
                            Text(verbatim: name).tag(Optional(name))
                        }
                    } label: {
                        Text("Store", bundle: .module)
                    }
                    .accessibilityIdentifier("settings.roaming.store")
                }
                .dialogForm()
            }
        } buttons: {
            Button(String(localized: "Cancel", bundle: .module), role: .cancel) { dismiss() }
                .keyboardShortcut(.cancelAction)
            Button(String(localized: "Roam", bundle: .module)) {
                guard let store else { return }
                dismiss()
                roam(store)
            }
            .buttonStyle(.glassProminent)
            .keyboardShortcut(.defaultAction)
            .disabled(store == nil)
            .accessibilityIdentifier("settings.roaming.roamThrough")
        }
        .task {
            await settings?.reload()
            store = store ?? stores.first
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("settings.roaming.roamSheet")
    }
}
