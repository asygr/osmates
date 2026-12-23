import OSMatesMobileDomain
import OSMatesMobilePresentation
import SwiftUI

struct MachineSettingsView: View {
    let reference: MachineReference
    @State private var model: MachineSettingsModel
    @State private var name = ""
    @FocusState private var isNaming: Bool
    @Environment(AppModel.self) private var app
    @Environment(ActionModel.self) private var actions
    @Environment(Navigation.self) private var navigation

    init(_ reference: MachineReference, in library: LibraryModel) {
        self.reference = reference
        _model = State(initialValue: MachineSettingsModel(reference, in: library))
    }

    private var isCurrent: Bool { app.library.isCurrent(reference.macID) }
    private var macName: String { app.library.mac(reference.macID)?.mac.name ?? "" }

    var body: some View {
        Group {
            if let settings = model.settings {
                Form {
                    if let job = app.library.job(of: reference), let machine, job.kind == .growDisk {
                        JobSection(job: job, machine: machine, macID: reference.macID)
                    }
                    general(settings)
                    hardware(settings)
                    network(settings)
                }
                .scrollDismissesKeyboard(.interactively)
            } else if case .failed(let failure) = model.page {
                NotReadView(failure: failure, macName: macName) { await model.read() }
            } else {
                ProgressView()
            }
        }
        .navigationTitle("Machine Settings")
        .navigationBarTitleDisplayMode(.inline)
        .saysWhenRead(from: reference.macID)
        .task(id: app.library.mark(of: reference)) {
            if !model.isSaving { await model.read() }
        }
        .onChange(of: model.settings?.name.value, initial: true) { _, saved in
            if let saved, !isNaming { name = saved }
        }
        .onDisappear { Task { await model.save() } }
        .onChange(of: model.refusal) {
            if model.refusal == .cannotConfirm {
                model.refusal = nil
                actions.needsHelp(with: reference.macID)
            }
        }
        .alert("The Setting Didn’t Change", isPresented: isRefused, presenting: model.refusal) { _ in
            Button("OK") {}
        } message: {
            Text(verbatim: $0.text(mac: macName))
        }
    }

    private var isRefused: Binding<Bool> {
        Binding {
            model.refusal != nil && model.refusal != .cannotConfirm
        } set: {
            if !$0 { model.refusal = nil }
        }
    }

    private var machine: MachineSummary? { app.library.machine(reference) }

    // MARK: - Sections

    private func general(_ settings: MachineSettings) -> some View {
        Section("General") {
            LabeledContent("Name") {
                TextField("Name", text: $name)
                    .besideLabel()
                    .autocorrectionDisabled()
                    .submitLabel(.done)
                    .focused($isNaming)
                    .onSubmit(rename)
                    .onChange(of: isNaming) { if !isNaming { rename() } }
            }
            // Typing goes on through a short cut of the connection.
            .disabled(!settings.name.isEditable || !(isCurrent || isNaming))
            if let setting = settings.startsAtLogin {
                Toggle("Start When You Log In", isOn: toggle(setting) { .init(startsAtLogin: $0) })
                    .disabled(!setting.isEditable || !isCurrent)
            }
            if let setting = settings.sound {
                Toggle("Sound", isOn: toggle(setting) { .init(sound: $0) })
                    .disabled(!setting.isEditable || !isCurrent)
            }
        }
    }

    private func rename() {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let saved = model.settings?.name.value else { return }
        if name.isEmpty { self.name = saved } else if name != saved { model.change(.init(name: name)) }
    }

    @ViewBuilder private func hardware(_ settings: MachineSettings) -> some View {
        let numbers = [settings.cpuCount, settings.memoryBytes, settings.displayCount, settings.diskBytes]
        if numbers.contains(where: { $0 != nil }) {
            Section {
                if let setting = settings.cpuCount {
                    numberRow("CPUs", setting) { .init(cpuCount: Int($0)) }
                }
                if let setting = settings.memoryBytes {
                    numberRow("Memory", setting, text: Sizes.memory) { .init(memoryBytes: $0) }
                }
                if let setting = settings.displayCount {
                    numberRow("Displays", setting) { .init(displayCount: Int($0)) }
                }
                if let setting = settings.diskBytes {
                    LabeledContent("Disk") { Text(verbatim: Sizes.memory(setting.setting.value)) }
                    if let action = machine?.action(.growDisk) {
                        Button(action.title) { navigation.growing = reference }
                            .disabled(!action.isAvailable || !isCurrent)
                    }
                }
            } header: {
                Text("Hardware")
            } footer: {
                why(numbers.compactMap { $0?.setting.problem })
            }
            shutDown(numbers.compactMap { $0?.setting.problem })
        }
    }

    // Only a value while it can't change: VoiceOver isn't told that a picker is disabled.
    @ViewBuilder private func numberRow(
        _ title: LocalizedStringKey, _ setting: NumberSetting, text: @escaping (Int64) -> String = { $0.formatted() },
        change: @escaping (Int64) -> SettingsChange
    ) -> some View {
        if setting.setting.isEditable, isCurrent {
            NumberPicker(title, value: number(setting, change), range: setting.range, text: text)
        } else {
            LabeledContent(title) { Text(verbatim: text(setting.setting.value)) }
        }
    }

    // The Mac's words, once.
    @ViewBuilder private func why(_ problems: [MacProblem]) -> some View {
        if let problem = problems.first { Text(verbatim: problem.title) }
    }

    @ViewBuilder private func shutDown(_ problems: [MacProblem]) -> some View {
        if problems.contains(where: { $0.code == MacProblem.settingNeedsMachineOff }), let machine,
            let action = machine.action(.shutDown), action.isAvailable
        {
            Section {
                Button(action.title) { Task { await actions.begin(action, of: machine, on: reference.macID) } }
                    .disabled(!isCurrent || app.library.isSending(to: machine.id, on: reference.macID))
            }
        }
    }

    @ViewBuilder private func network(_ settings: MachineSettings) -> some View {
        if settings.network != nil || settings.internetAccess != nil {
            Section {
                if let setting = settings.network {
                    ChoicePicker("Network", setting: setting, canChange: isCurrent) { change(.init(network: $0)) }
                }
                if let setting = settings.internetAccess {
                    ChoicePicker("Access", setting: setting, canChange: isCurrent) { change(.init(internetAccess: $0)) }
                }
            } header: {
                Text("Network")
            } footer: {
                why([settings.network?.setting.problem, settings.internetAccess?.setting.problem].compactMap(\.self))
            }
        }
    }

    private func change(_ change: NetworkChange) {
        let name = machine?.name ?? ""
        let reason = String(localized: "Change the network of “\(name)”", comment: "Confirmed with Touch ID")
        Task { await model.change(change, reason: reason) }
    }

    // MARK: - Bindings

    private func toggle(_ setting: Setting<Bool>, _ change: @escaping (Bool) -> SettingsChange) -> Binding<Bool> {
        Binding {
            setting.value
        } set: {
            model.change(change($0))
        }
    }

    private func number(
        _ setting: NumberSetting, _ change: @escaping (Int64) -> SettingsChange
    ) -> Binding<Int64> {
        Binding {
            setting.setting.value
        } set: {
            model.change(change($0))
        }
    }
}

private struct ChoicePicker: View {
    let title: LocalizedStringKey
    let setting: ChoiceSetting
    let canChange: Bool
    let choose: (String) -> Void

    init(
        _ title: LocalizedStringKey, setting: ChoiceSetting, canChange: Bool, choose: @escaping (String) -> Void
    ) {
        self.title = title
        self.setting = setting
        self.canChange = canChange
        self.choose = choose
    }

    var body: some View {
        let value = setting.setting.value
        let chosen = setting.choices.first { $0.id == value }
        if setting.setting.isEditable, canChange {
            Picker(
                title,
                selection: Binding {
                    value
                } set: {
                    choose($0)
                }
            ) {
                ForEach(setting.choices) { Text(verbatim: $0.title).tag($0.id) }
                // One of a newer Mac.
                if chosen == nil { Text(verbatim: value).tag(value) }
            }
        } else {
            LabeledContent(title) { Text(verbatim: chosen?.title ?? value) }
        }
    }
}
