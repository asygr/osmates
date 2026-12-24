import OSMatesMobileDomain
import OSMatesMobilePresentation
import SwiftUI

struct ActivityView: View {
    let reference: MachineReference
    @State private var model: ActivityModel
    @Environment(AppModel.self) private var app

    init(_ reference: MachineReference, in library: LibraryModel) {
        self.reference = reference
        _model = State(initialValue: ActivityModel(reference, in: library))
    }

    var body: some View {
        @Bindable var model = model
        let macID = reference.macID
        let machine = app.library.machine(reference)
        Group {
            switch model.page {
            case .loading: ProgressView()
            case .failed(let failure):
                NotReadView(failure: failure, macName: app.library.mac(macID)?.mac.name ?? "") { await model.read() }
            case .shown:
                List {
                    if let job = app.library.job(of: reference), let machine {
                        JobSection(job: job, machine: machine, macID: macID)
                    }
                    ForEach(model.groups) { group in
                        Section {
                            ForEach(group.steps) { ActivityRow(step: $0) }
                            if group.agent != nil, group.id == model.groups.first(where: { $0.agent != nil })?.id,
                                let machine, let action = machine.action(.undoSession)
                            {
                                UndoButton(action: action, machine: machine, macID: macID)
                            }
                        } header: {
                            if let agent = group.agent { Text(verbatim: agent) } else { Text("Without an Agent") }
                        }
                    }
                    if model.hasMore {
                        // Read once it comes on screen.
                        ProgressView()
                            .frame(maxWidth: .infinity)
                            .listRowBackground(Color.clear)
                            .task(id: model.steps.count) { await model.readMore() }
                    }
                }
                .overlay {
                    if model.steps.isEmpty {
                        ContentUnavailableView("No Activity", systemImage: "list.bullet.rectangle")
                    }
                }
                .refreshable { await model.read() }
            }
        }
        .navigationTitle("Activity")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Menu("Show", systemImage: "line.3.horizontal.decrease") {
                    Picker("Show", selection: $model.actor) {
                        Text("Everything").tag(ActivityStep.Actor?.none)
                        Text("Agents").tag(ActivityStep.Actor?.some(.agent))
                        Text("People").tag(ActivityStep.Actor?.some(.person))
                        Text(verbatim: "OSMates").tag(ActivityStep.Actor?.some(.osmates))
                    }
                    .pickerStyle(.inline)
                }
            }
        }
        .saysWhenRead(from: macID)
        .task(id: Need(mark: app.library.mark(of: reference), actor: model.actor)) { await model.read() }
    }

    private struct Need: Hashable {
        var mark: ReadMark?
        var actor: ActivityStep.Actor?
    }
}

private struct UndoButton: View {
    let action: MachineAction
    let machine: MachineSummary
    let macID: String
    @Environment(AppModel.self) private var app
    @Environment(ActionModel.self) private var actions

    var body: some View {
        Button(action.title, role: action.role) {
            Task { await actions.begin(action, of: machine, on: macID) }
        }
        .disabled(
            !action.isAvailable || !app.library.isCurrent(macID) || app.library.isSending(to: machine.id, on: macID))
    }
}

private struct ActivityRow: View {
    let step: ActivityStep
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        Label {
            VStack(alignment: .leading) {
                Text(verbatim: step.title)
                if let program = step.program {
                    Text(verbatim: program).font(.subheadline).foregroundStyle(.secondary)
                }
                if let outcome = step.outcome.text {
                    Text(verbatim: [outcome, step.problem?.text].compactMap(\.self).joined(separator: ". "))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                Text(verbatim: step.time.shortMoment)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        } icon: {
            if !typeSize.isAccessibilitySize {
                Image(systemName: step.action.symbol).foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

extension ActivityStep.Outcome {
    // Nothing for what went well.
    fileprivate var text: String? {
        switch self {
        case .done: nil
        case .failed: String(localized: "Failed")
        case .refused: String(localized: "Refused", comment: "What an agent asked for")
        case .asked: String(localized: "Waiting for an Answer", comment: "What an agent asked for")
        case .other(let word): word
        }
    }
}

extension ActivityStep.Action {
    fileprivate var symbol: String {
        switch self {
        case .look: "eye"
        case .click, .useControl: "cursorarrow"
        case .type: "keyboard"
        case .run: "terminal"
        case .readFile: "doc"
        case .writeFile: "square.and.pencil"
        case .copyFile: "doc.on.doc"
        case .useClipboard: "clipboard"
        case .takeSnapshot: "camera"
        case .revert: "arrow.uturn.backward"
        case .power: "power"
        case .changeSettings: "gear"
        case .changeNetwork: "network"
        case .startSession: "play"
        case .endSession: "stop"
        case .takeControl, .returnControl: "hand.raised"
        case .ask, .answer: "questionmark.bubble"
        case .create: "plus"
        case .clone: "plus.square.on.square"
        case .delete: "trash"
        case .move: "arrow.right"
        case .signIn: "person"
        case .other: "circle"
        }
    }
}
