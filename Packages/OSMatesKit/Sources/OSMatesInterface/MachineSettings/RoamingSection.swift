import OSMatesDomain
import OSMatesPresentation
import SwiftUI

// Roam Through… for a machine that doesn't roam; for one that does, its store, where it is, and Stop Roaming…, also on
// this Mac alone when its store is out of reach. Each runs as a roam job, which the library shows (ADR-0260 points 22
// and 23). Starting to roam needs Pro; stopping never does (point 20).
struct RoamingSection: View {
    @Environment(LibraryModel.self) private var library: LibraryModel?
    @Environment(RoamingSettingsModel.self) private var settings: RoamingSettingsModel?
    @Environment(AccountModel.self) private var account: AccountModel?
    @Environment(SettingsNavigation.self) private var settingsNavigation: SettingsNavigation?
    @Environment(\.openWindow) private var openWindow
    @Environment(SoftwareUpdater.self) private var updater: SoftwareUpdater?
    @Environment(\.openURL) private var openURL
    let configuration: MachineDetails
    @State private var isChoosingStore = false
    @State private var stopping: Bool?
    @State private var problem: (any Error)?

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
                    Button(String(localized: "Stop Roaming on This Mac Only…", bundle: .module)) { stopping = true }
                        .disabled(!canStop(local: true))
                        .help(String(localized: "For a store this Mac can’t reach", bundle: .module))
                        .accessibilityIdentifier("settings.roaming.stopHere")
                    Button(String(localized: "Stop Roaming…", bundle: .module)) { stopping = false }
                        .disabled(!canStop(local: false))
                        .accessibilityIdentifier("settings.roaming.stop")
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
                    Text(verbatim: roam.message)
                }
                .accessibilityIdentifier("settings.roaming.job")
            }
            if let problem {
                ExplanationView(
                    RoamingRecovery.explanation(
                        problem, performing: RoamingRecovery.performed.union([.roamingSettings])),
                    perform: {
                        RoamingRecovery.perform(
                            $0, openURL: openURL, settings: settingsNavigation, openWindow: openWindow,
                            updater: updater)
                    }
                )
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
                Task { problem = await library.roam(entry, through: store) }
            } openSettings: {
                SettingsNavigation.show(.roaming, in: settingsNavigation, with: openWindow)
            }
            .environment(settings)
        }
        .confirmationDialog(
            stopping == true
                ? Text("Stop roaming “\(configuration.name)” on this Mac only?", bundle: .module)
                : Text("Stop roaming “\(configuration.name)”?", bundle: .module),
            isPresented: Binding(get: { stopping != nil }, set: { if !$0 { stopping = nil } }),
            titleVisibility: .visible, presenting: stopping
        ) { local in
            Button(role: .destructive) {
                guard let entry, let library else { return }
                Task { problem = await library.stopRoaming(entry, local: local) }
            } label: {
                local
                    ? Text("Stop Roaming on This Mac Only", bundle: .module) : Text("Stop Roaming", bundle: .module)
            }
        } message: { local in
            let store = configuration.roaming?.store ?? ""
            if local {
                Text(
                    "The store keeps “\(configuration.name)”’s checkpoints and pointer. Another Mac of “\(store)” can still force its move, and then two copies run: this one, and that Mac’s from the last checkpoint.",
                    bundle: .module)
            } else {
                Text(
                    "Its checkpoints leave “\(store)”, and it stays on this Mac as a machine that doesn’t roam.",
                    bundle: .module)
            }
        }
    }

    // Only the machine's Mac stops its roaming, with no job of it under way; without the store, also once the store
    // lost its pointer.
    private func canStop(local: Bool) -> Bool {
        guard entry != nil, !isBusy else { return false }
        switch place {
        case .here: return true
        case .missing: return local
        default: return false
        }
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
