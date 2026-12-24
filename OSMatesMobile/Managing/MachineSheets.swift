import OSMatesMobileDomain
import OSMatesMobilePresentation
import SwiftUI

extension View {
    // The sheets and the alert that a machine's actions open, over the window.
    func machineSheets(_ navigation: Navigation, _ app: AppModel) -> some View {
        modifier(MachineSheets(navigation: navigation, app: app))
    }
}

private struct MachineSheets: ViewModifier {
    @Bindable var navigation: Navigation
    let app: AppModel
    @State private var name = ""
    @State private var refusal: MacFailure?
    @State private var refusedMac = ""

    func body(content: Content) -> some View {
        content
            .sheet(item: $navigation.creating) { NewMachineView(model: $0, app: app) }
            .sheet(item: $navigation.cloning) { CloneMachineView(source: $0, app: app) }
            .sheet(item: $navigation.snapshotting) { TakeSnapshotView(reference: $0, app: app) }
            .sheet(item: $navigation.growing) { GrowDiskView(reference: $0, app: app) }
            .alert("Rename Machine", isPresented: $navigation.renaming.isPresent(), presenting: navigation.renaming) {
                reference in
                TextField("Name", text: $name)
                Button("Rename") { rename(reference) }
                    .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
                Button("Cancel", role: .cancel) {}
            }
            .onChange(of: navigation.renaming) {
                if let reference = navigation.renaming { name = app.library.machine(reference)?.name ?? "" }
            }
            .alert("The Machine Wasn’t Renamed", isPresented: $refusal.isPresent(), presenting: refusal) { _ in
                Button("OK") {}
            } message: {
                Text(verbatim: $0.text(mac: refusedMac))
            }
    }

    private func rename(_ reference: MachineReference) {
        let library = app.library
        Task {
            do throws(MacFailure) {
                try await library.rename(reference, to: name)
            } catch {
                refusedMac = library.mac(reference.macID)?.mac.name ?? ""
                refusal = error
            }
        }
    }
}

// A form with Cancel and one button that sends an order. It closes once the Mac took it.
private struct OrderSheet<Fields: View>: View {
    let title: LocalizedStringResource
    let button: LocalizedStringResource
    // Nil while something is missing.
    let request: ActionModel.Request?
    let app: AppModel
    @ViewBuilder let fields: Fields
    @State private var actions: ActionModel
    @Environment(\.dismiss) private var dismiss

    init(
        _ title: LocalizedStringResource, button: LocalizedStringResource, request: ActionModel.Request?,
        app: AppModel, @ViewBuilder fields: () -> Fields
    ) {
        self.title = title
        self.button = button
        self.request = request
        self.app = app
        self.fields = fields()
        _actions = State(initialValue: ActionModel(app, isForOneOrder: true))
    }

    var body: some View {
        NavigationStack {
            Form { fields }
                .disabled(actions.isSending)
                .navigationTitle(Text(title))
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel", systemImage: "xmark", role: .cancel) { dismiss() }
                            .keyboardShortcut(.cancelAction)
                            // The order is on its way, and what comes of it is shown here.
                            .disabled(actions.isSending)
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        if actions.isSending {
                            ProgressView()
                        } else {
                            Button(role: .confirm, action: send) { Text(button) }
                                .keyboardShortcut(.defaultAction)
                                .disabled(request == nil)
                        }
                    }
                }
        }
        .environment(actions)
        .orders(actions) { _ in dismiss() }
        .interactiveDismissDisabled(actions.isSending)
    }

    private func send() {
        guard let request else { return }
        Task {
            if await actions.perform(request) != nil { dismiss() }
        }
    }
}

// MARK: - New machine

struct NewMachineView: View {
    @Bindable var model: NewMachineModel
    let app: AppModel

    var body: some View {
        OrderSheet(
            "New Machine", button: "Create",
            request: model.order.map { .init($0, on: model.macID, name: model.name) }, app: app
        ) {
            if model.macs.count > 1 {
                Section {
                    Picker("Mac", selection: $model.macID) {
                        ForEach(model.macs) { Text(verbatim: $0.mac.name).tag($0.id) }
                    }
                }
            }
            switch model.page {
            case .loading:
                Section { ProgressView().frame(maxWidth: .infinity) }
            case .failed(let failure):
                NotReadView(failure: failure, macName: app.library.mac(model.macID)?.mac.name ?? "") {
                    await model.read()
                }
            case .shown: fields
            }
        }
        .task(id: model.macID) { await model.read() }
        .task(id: Need(system: model.systemID, disk: model.diskBytes)) {
            // One question for a disk that is chosen step by step.
            guard (try? await Task.sleep(for: .milliseconds(300))) != nil else { return }
            await model.readEstimate()
        }
    }

    private struct Need: Hashable {
        var system: String?
        var disk: Int64
    }

    @ViewBuilder private var fields: some View {
        Section {
            Picker("System", selection: $model.systemID) {
                let systems = model.systems.filter { !$0.isTemplate }
                let templates = model.systems.filter(\.isTemplate)
                Section { ForEach(systems) { row($0) } }
                if !templates.isEmpty { Section("Templates") { ForEach(templates) { row($0) } } }
            }
            .pickerStyle(.navigationLink)
            LabeledContent("Name") {
                TextField("Name", text: $model.name)
                    .besideLabel()
                    .autocorrectionDisabled()
                    .submitLabel(.done)
            }
        }
        if let system = model.system {
            if system.password != .notAsked { account(system) }
            hardware(system)
        }
        if let estimate = model.estimate {
            Section {
                LabeledContent("Download") { Text(verbatim: Sizes.disk(estimate.downloadBytes)) }
                LabeledContent("Space Needed") { Text(verbatim: Sizes.disk(estimate.neededBytes)) }
                LabeledContent("Free on the Mac") { Text(verbatim: Sizes.disk(estimate.availableBytes)) }
            } footer: {
                if estimate.neededBytes > estimate.availableBytes {
                    Text("Your Mac doesn’t have enough free space.")
                }
            }
        }
    }

    private func row(_ system: CatalogSystem) -> some View {
        VStack(alignment: .leading) {
            Text(verbatim: system.title)
            if let problem = system.problem {
                Text(verbatim: problem.words).font(.footnote).foregroundStyle(.secondary)
            }
        }
        .tag(String?.some(system.id))
        .selectionDisabled(!system.isAvailable)
    }

    private func account(_ system: CatalogSystem) -> some View {
        Section {
            if system.takesUserName {
                LabeledContent("User Name") {
                    TextField("Optional", text: $model.userName)
                        .besideLabel()
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .textContentType(.username)
                }
            }
            password("Password", $model.password, system)
            password("Repeat Password", $model.passwordAgain, system)
        } footer: {
            if model.lack == .repeatedPassword, !model.passwordAgain.isEmpty {
                Text("The passwords don’t match.")
            } else {
                Text("You sign in to the machine with it.")
            }
        }
    }

    private func password(_ title: LocalizedStringKey, _ text: Binding<String>, _ system: CatalogSystem) -> some View {
        LabeledContent(title) {
            SecureField(system.password == .required ? "Required" : "Optional", text: text)
                .besideLabel()
                .textContentType(.newPassword)
        }
    }

    @ViewBuilder private func hardware(_ system: CatalogSystem) -> some View {
        if system.cpuCount != nil || system.memoryBytes != nil || system.diskBytes != nil {
            Section("Hardware") {
                if let range = system.cpuCount { NumberPicker("CPUs", value: $model.cpuCount, range: range) }
                if let range = system.memoryBytes {
                    NumberPicker("Memory", value: $model.memoryBytes, range: range, text: Sizes.memory)
                }
                if let range = system.diskBytes {
                    NumberPicker("Disk", value: $model.diskBytes, range: range, text: Sizes.memory)
                }
            }
        }
    }
}

// Within the limits the Mac gave.
struct NumberPicker: View {
    let title: LocalizedStringKey
    @Binding var value: Int64
    let range: NumberRange
    let text: (Int64) -> String

    init(
        _ title: LocalizedStringKey, value: Binding<Int64>, range: NumberRange,
        text: @escaping (Int64) -> String = { $0.formatted() }
    ) {
        self.title = title
        _value = value
        self.range = range
        self.text = text
    }

    var body: some View {
        Picker(title, selection: $value) {
            ForEach(range.choices(with: value), id: \.self) { Text(verbatim: text($0)).tag($0) }
        }
    }
}

// MARK: - Clone

struct CloneMachineView: View {
    let source: CloneSource
    let app: AppModel
    @State private var name: String

    init(source: CloneSource, app: AppModel) {
        self.source = source
        self.app = app
        let original = app.library.machine(source.machine)?.name ?? ""
        _name = State(initialValue: String(localized: "\(original) copy", comment: "The name of a machine’s copy"))
    }

    private var request: ActionModel.Request? {
        let name = name.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty, let machine = app.library.machine(source.machine) else { return nil }
        return .init(
            .machine(machine.id, .clone(CloneOrder(name: name, snapshotID: source.snapshot?.id))),
            on: source.machine.macID, name: machine.name)
    }

    var body: some View {
        OrderSheet("Clone Machine", button: "Clone", request: request, app: app) {
            Section {
                LabeledContent("Name") {
                    TextField("Name", text: $name)
                        .besideLabel()
                        .autocorrectionDisabled()
                        .submitLabel(.done)
                }
                if let snapshot = source.snapshot {
                    LabeledContent("From") { Text(verbatim: snapshot.shownTitle) }
                }
            } footer: {
                if source.snapshot == nil {
                    Text("The copy is a machine of its own, with everything on the disk now.")
                } else {
                    Text("The copy is a machine of its own, with everything on the disk when the snapshot was taken.")
                }
            }
        }
        .halfHighSheet()
    }
}

// MARK: - Take snapshot

struct TakeSnapshotView: View {
    let reference: MachineReference
    let app: AppModel
    @State private var name = ""
    @State private var includesMemory = true

    private var machine: MachineSummary? { app.library.machine(reference) }
    private var canIncludeMemory: Bool { machine?.canDo(.takeSnapshot) == true }

    private var request: ActionModel.Request? {
        guard let machine, machine.snapshotAction?.isAvailable == true else { return nil }
        let name = name.trimmingCharacters(in: .whitespaces)
        return .init(
            .machine(
                machine.id,
                .takeSnapshot(
                    name: name.isEmpty ? nil : name, includesMemory: includesMemory && canIncludeMemory,
                    acceptsStall: false)),
            on: reference.macID, name: machine.name)
    }

    var body: some View {
        OrderSheet("Take Snapshot", button: "Take", request: request, app: app) {
            Section {
                LabeledContent("Name") {
                    TextField("Optional", text: $name)
                        .besideLabel()
                        .submitLabel(.done)
                }
                if canIncludeMemory { Toggle("Include Memory", isOn: $includesMemory) }
            } footer: {
                if let problem = machine?.snapshotAction?.problem {
                    Text(verbatim: problem.words)
                } else if includesMemory, canIncludeMemory {
                    Text("Going back to it opens the machine as it is now, with its apps.")
                } else {
                    Text("Going back to it returns the disk, and nothing that is open now.")
                }
            }
        }
        .halfHighSheet()
    }
}

// MARK: - Disk

struct GrowDiskView: View {
    let reference: MachineReference
    let app: AppModel
    @State private var range: NumberRange?
    @State private var failure: MacFailure?
    @State private var bytes: Int64 = 0

    private var machine: MachineSummary? { app.library.machine(reference) }

    private var request: ActionModel.Request? {
        guard let machine, let now = machine.diskBytes, bytes > now else { return nil }
        return .init(.machine(machine.id, .growDisk(to: bytes)), on: reference.macID, name: machine.name)
    }

    var body: some View {
        OrderSheet("Make Disk Larger", button: "Change", request: request, app: app) {
            Section {
                if let disk = machine?.diskBytes {
                    LabeledContent("Now") { Text(verbatim: Sizes.memory(disk)) }
                }
                if let range {
                    NumberPicker("New Size", value: $bytes, range: range, text: Sizes.memory)
                } else if let failure {
                    Text(verbatim: failure.text(mac: app.library.mac(reference.macID)?.mac.name ?? ""))
                } else {
                    ProgressView()
                }
            } footer: {
                Text("A disk can’t be made smaller again.")
            }
        }
        .halfHighSheet()
        .task { await read() }
    }

    private func read() async {
        let model = MachineSettingsModel(reference, in: app.library)
        await model.read()
        if case .failed(let failure) = model.page { self.failure = failure }
        guard let disk = model.settings?.diskBytes else { return }
        bytes = disk.setting.value
        range = disk.range
    }
}
