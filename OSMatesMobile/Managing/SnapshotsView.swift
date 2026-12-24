import OSMatesMobileDomain
import OSMatesMobilePresentation
import SwiftUI

struct SnapshotsView: View {
    let reference: MachineReference
    @State private var model: SnapshotsModel
    @Environment(AppModel.self) private var app
    @Environment(Navigation.self) private var navigation

    init(_ reference: MachineReference, in library: LibraryModel) {
        self.reference = reference
        _model = State(initialValue: SnapshotsModel(reference, in: library))
    }

    var body: some View {
        let mac = app.library.mac(reference.macID)
        let machine = app.library.machine(reference)
        let isCurrent = app.library.isCurrent(reference.macID)
        Group {
            switch model.page {
            case .loading: ProgressView()
            case .failed(let failure):
                NotReadView(failure: failure, macName: mac?.mac.name ?? "") { await model.read() }
            case .shown(let list):
                List {
                    if let job = app.library.job(of: reference), let machine, job.isAboutSnapshots {
                        JobSection(job: job, machine: machine, macID: reference.macID)
                    }
                    Section {
                        ForEach(list.snapshots) { snapshot in
                            NavigationLink(value: Route.snapshot(reference, id: snapshot.id)) {
                                SnapshotRow(snapshot: snapshot, model: model)
                            }
                            .swipeActions {
                                if isCurrent, let machine, let action = machine.action(.deleteSnapshot) {
                                    DeleteSnapshotButton(
                                        snapshot: snapshot, action: action, machine: machine, macID: reference.macID)
                                }
                            }
                        }
                    }
                }
                .overlay {
                    if list.snapshots.isEmpty {
                        ContentUnavailableView {
                            Label("No Snapshots", systemImage: "camera")
                        } description: {
                            Text("A snapshot keeps the machine as it is now, so that you can go back to it.")
                        } actions: {
                            Group {
                                if isCurrent, machine?.snapshotAction?.isAvailable == true {
                                    Button("Take Snapshot…") { navigation.snapshotting = reference }
                                }
                            }
                            .pageActions()
                        }
                    }
                }
                .refreshable { await model.read() }
            }
        }
        .navigationTitle("Snapshots")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if let action = machine?.snapshotAction {
                ToolbarItem(placement: .primaryAction) {
                    Button("Take Snapshot…", systemImage: "plus") { navigation.snapshotting = reference }
                        .disabled(!action.isAvailable || !isCurrent)
                }
            }
        }
        .saysWhenRead(from: reference.macID)
        .task(id: app.library.mark(of: reference)) { await model.read() }
    }
}

extension MacJob {
    var isAboutSnapshots: Bool {
        switch kind {
        case .snapshot, .revert, .deleteSnapshot, .undo: true
        default: false
        }
    }
}

struct DeleteSnapshotButton: View {
    let snapshot: MachineSnapshot
    let action: MachineAction
    let machine: MachineSummary
    let macID: String
    @Environment(AppModel.self) private var app
    @Environment(ActionModel.self) private var actions

    var body: some View {
        Button(action.title, systemImage: action.symbol, role: .destructive) {
            Task { await actions.delete(snapshot, action, of: machine, on: macID) }
        }
        .disabled(!action.isAvailable || !app.library.isCurrent(macID))
    }
}

private struct SnapshotRow: View {
    let snapshot: MachineSnapshot
    let model: SnapshotsModel
    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .headline) private var width = 72

    var body: some View {
        HStack {
            if !typeSize.isAccessibilitySize {
                Rectangle()
                    .fill(.quaternary)
                    .aspectRatio(CGSize(width: 16, height: 10), contentMode: .fit)
                    .overlay {
                        if let picture = model.png(of: snapshot).flatMap(UIImage.init(data:)) {
                            Image(uiImage: picture).resizable().scaledToFill()
                        } else {
                            Image(systemName: "internaldrive").foregroundStyle(.secondary)
                        }
                    }
                    .clipShape(.rect(corners: .concentric(minimum: 6), isUniform: true))
                    .overlay {
                        ConcentricRectangle(corners: .concentric(minimum: 6), isUniform: true).stroke(.separator)
                    }
                    .frame(width: width)
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading) {
                HStack(alignment: .firstTextBaseline) {
                    Text(verbatim: snapshot.shownTitle).lineLimit(typeSize.isAccessibilitySize ? 3 : 2)
                    if snapshot.isKept {
                        Image(systemName: "pin")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .accessibilityLabel("Kept")
                    }
                }
                Text(snapshot.createdAt, format: .dateTime.month().day().hour().minute())
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Text(verbatim: snapshot.contents.text)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityInputLabels([Text(verbatim: snapshot.shownTitle)])
        .task { await model.loadPicture(of: snapshot) }
    }
}

extension MachineSnapshot.Contents {
    var text: String {
        switch self {
        case .disk: String(localized: "Disk")
        case .diskAndMemory: String(localized: "Memory and Disk")
        case .diskAfterPowerCut: String(localized: "Disk, as after a power cut")
        case .other(let word): word
        }
    }
}

// MARK: - One snapshot

struct SnapshotView: View {
    let reference: MachineReference
    let id: String
    @State private var model: SnapshotsModel
    @State private var isRenaming = false
    @State private var name = ""
    @State private var refusal: MacFailure?
    @State private var isChangingKept = false
    @Environment(AppModel.self) private var app
    @Environment(ActionModel.self) private var actions
    @Environment(Navigation.self) private var navigation

    init(_ reference: MachineReference, id: String, in library: LibraryModel) {
        self.reference = reference
        self.id = id
        _model = State(initialValue: SnapshotsModel(reference, in: library))
    }

    var body: some View {
        let mac = app.library.mac(reference.macID)
        Group {
            if let snapshot = model.snapshot(id), let list = model.list {
                Form { content(snapshot, list) }
            } else if case .failed(let failure) = model.page {
                NotReadView(failure: failure, macName: mac?.mac.name ?? "") { await model.read() }
            } else if model.list != nil {
                ContentUnavailableView(
                    "Snapshot Not Found", systemImage: "questionmark.square.dashed",
                    description: Text("It was deleted."))
            } else {
                ProgressView()
            }
        }
        .navigationTitle(model.snapshot(id).map { Text(verbatim: $0.shownTitle) } ?? Text("Snapshot"))
        .navigationBarTitleDisplayMode(.inline)
        .saysWhenRead(from: reference.macID)
        .task(id: app.library.mark(of: reference)) { await model.read() }
        .task(id: model.snapshot(id)?.id) {
            if let snapshot = model.snapshot(id) { await model.loadPicture(of: snapshot) }
        }
        .alert("Rename Snapshot", isPresented: $isRenaming) {
            TextField("Name", text: $name)
            Button("Rename") { rename() }
                .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
            Button("Cancel", role: .cancel) {}
        }
        .alert("The Snapshot Didn’t Change", isPresented: $refusal.isPresent(), presenting: refusal) { _ in
            Button("OK") {}
        } message: {
            Text(verbatim: $0.text(mac: mac?.mac.name ?? ""))
        }
    }

    @ViewBuilder private func content(_ snapshot: MachineSnapshot, _ list: SnapshotList) -> some View {
        let machine = app.library.machine(reference)
        let isCurrent = app.library.isCurrent(reference.macID)
        if let job = app.library.job(of: reference), let machine, job.isAboutSnapshots {
            JobSection(job: job, machine: machine, macID: reference.macID)
        }
        if let picture = model.png(of: snapshot).flatMap(UIImage.init(data:)) {
            Section {
                ScreenPicture(picture: picture)
                    .accessibilityLabel("Screen in “\(snapshot.shownTitle)”")
            }
        }
        Section {
            LabeledContent("Taken") {
                Text(snapshot.createdAt, format: .dateTime.year().month().day().hour().minute())
            }
            LabeledContent("Contents") { Text(verbatim: snapshot.contents.text) }
            LabeledContent("Reason") { Text(verbatim: snapshot.origin.text) }
            if let bytes = snapshot.reclaimableBytes {
                LabeledContent("Deleting Frees") { Text(verbatim: Sizes.disk(bytes)) }
            }
        }
        Section {
            Toggle("Keep", isOn: kept(snapshot)).disabled(isChangingKept || !isCurrent)
        } footer: {
            Text("OSMates doesn’t delete a kept snapshot by itself.")
        }
        if let machine {
            if let action = machine.action(.revert) {
                Section {
                    Button(action.title, role: action.role) {
                        Task {
                            await actions.revert(action, of: machine, on: reference.macID, to: snapshot, in: list)
                        }
                    }
                    .disabled(
                        !action.isAvailable || !isCurrent
                            || app.library.isSending(to: machine.id, on: reference.macID))
                } footer: {
                    if let problem = action.problem { Text(verbatim: problem.words) }
                }
            }
            Section {
                if app.library.mac(reference.macID)?.can(.cloneMachines) == true, let action = machine.action(.clone) {
                    Button("New Machine from This…") {
                        navigation.cloning = CloneSource(reference, snapshot: snapshot)
                    }
                    .disabled(!action.isAvailable || !isCurrent)
                }
                Button("Rename…") {
                    name = snapshot.isNamed ? snapshot.title : ""
                    isRenaming = true
                }
                .disabled(!isCurrent)
            }
            if let action = machine.action(.deleteSnapshot) {
                Section {
                    DeleteSnapshotButton(
                        snapshot: snapshot, action: action, machine: machine, macID: reference.macID
                    )
                    .labelStyle(.titleOnly)
                }
            }
        }
    }

    // It stays as the Mac has it until the Mac answers.
    private func kept(_ snapshot: MachineSnapshot) -> Binding<Bool> {
        Binding {
            snapshot.isKept
        } set: { isKept in
            isChangingKept = true
            Task {
                do throws(MacFailure) {
                    let reason = String(
                        localized: "Let OSMates delete “\(snapshot.shownTitle)”", comment: "Confirmed with Touch ID")
                    try await model.keep(isKept, snapshot, reason: reason)
                } catch {
                    show(error)
                }
                isChangingKept = false
            }
        }
    }

    private func rename() {
        guard let snapshot = model.snapshot(id) else { return }
        Task {
            do throws(MacFailure) { try await model.rename(snapshot, to: name) } catch { show(error) }
        }
    }

    private func show(_ failure: MacFailure) {
        switch failure {
        case .keys(.cancelled): break
        case .cannotConfirm: actions.needsHelp(with: reference.macID)
        default: refusal = failure
        }
    }
}

extension MachineSnapshot.Origin {
    var text: String {
        switch self {
        case .person: String(localized: "Taken by You")
        case .agent: String(localized: "Taken by an Agent")
        case .agentSession: String(localized: "Before an Agent’s Session")
        case .guest: String(localized: "Asked for in the Machine")
        case .schedule: String(localized: "Schedule")
        case .beforeRevert: String(localized: "Before a Revert")
        case .beforeUpdate: String(localized: "Before an OSMates Update")
        case .beforeDrivers: String(localized: "Before New Drivers")
        case .beforeSystemUpdate: String(localized: "Before a System Update")
        case .move: String(localized: "Move to Another Mac")
        case .other(let word): word
        }
    }
}
