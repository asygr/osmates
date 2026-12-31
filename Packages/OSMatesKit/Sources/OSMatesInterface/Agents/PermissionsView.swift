import OSMatesApplication
import OSMatesDomain
import OSMatesPresentation
import SwiftUI

public struct PermissionsHost {
    public var answer: @MainActor (WaitingQuestion) -> Void
    public var chooseFolder: @MainActor () -> URL?
    public var chooseProgram: @MainActor () -> String?

    public init(
        answer: @escaping @MainActor (WaitingQuestion) -> Void = { _ in },
        chooseFolder: @escaping @MainActor () -> URL? = { nil },
        chooseProgram: @escaping @MainActor () -> String? = { nil }
    ) {
        self.answer = answer
        self.chooseFolder = chooseFolder
        self.chooseProgram = chooseProgram
    }
}

public struct PermissionsView: View {
    private let model: PermissionsModel
    private let questions: [WaitingQuestion]
    private let machines: MachineFilter
    private let host: PermissionsHost
    @Binding private var search: String
    @Binding private var isInspectorShown: Bool
    @State private var selection: PermissionsModel.Selection?
    @FocusState private var isFocused: Bool
    @State private var editing: EditorItem?
    @State private var removingAll: AgentClient?

    public init(
        model: PermissionsModel, questions: [WaitingQuestion], search: Binding<String>, machines: MachineFilter,
        isInspectorShown: Binding<Bool>, host: PermissionsHost
    ) {
        self.model = model
        self.questions = questions
        self.machines = machines
        self.host = host
        _search = search
        _isInspectorShown = isInspectorShown
    }

    public var body: some View {
        content
            .plainToolbar()
            .toolbar { toolbar }
            .inspector(isPresented: $isInspectorShown) {
                PermissionsInspector(
                    client: model.agent(of: selection, among: questions),
                    known: model.known(of: selection, among: questions)
                )
                .inspectorColumnWidth(min: 240, ideal: 300, max: 420)
            }
            .sheet(item: $editing) { item in
                GrantEditorView(
                    model: model, editor: item.editor, chooseFolder: host.chooseFolder,
                    chooseProgram: host.chooseProgram, done: { editing = nil }
                )
            }
            .alert(
                isPresented: Binding(get: { model.failure != nil }, set: { if !$0 { model.failure = nil } }),
                error: model.failure.map {
                    RecoverableFailure(title: AgentWords.failureTitle($0.action), error: $0.error, performing: [])
                }
            ) { _ in
                Button(String(localized: "OK", bundle: .module), role: .cancel) {}
                    .keyboardShortcut(.defaultAction)
            } message: { failure in
                Text(verbatim: failure.shownSuggestion)
            }
            .confirmationDialog(
                removingAll.map(AgentWords.removeEverythingQuestion) ?? "",
                isPresented: Binding(get: { removingAll != nil }, set: { if !$0 { removingAll = nil } })
            ) {
                Button(String(localized: "Remove Everything", bundle: .module), role: .destructive) {
                    if let client = removingAll {
                        Task { await model.removeAll(client: client.key) }
                    }
                }
                Button(String(localized: "Cancel", bundle: .module), role: .cancel) {}
            } message: {
                Text("It asks again the next time it uses a machine.", bundle: .module)
            }
    }

    private var waiting: [WaitingQuestion] {
        model.waiting(questions, matching: search)
    }

    private var groups: [PermissionsModel.ClientGroup] {
        model.groups(matching: search)
    }

    @ViewBuilder private var content: some View {
        if !model.isLoaded {
            if let problem = model.problem {
                BackgroundServiceUnavailableView(.notResponding(Explanation(problem))) {
                    Button(BackgroundServiceWords.title(of: .reconnect)) { Task { await model.load() } }
                        .buttonStyle(.glassProminent)
                }
            } else {
                ProgressView(String(localized: "Loading Permissions", bundle: .module))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        } else if model.permissions.clients.isEmpty, questions.isEmpty, model.problem == nil {
            MessagePage(
                symbol: "person.badge.key", title: String(localized: "No Agent Has Asked Yet", bundle: .module),
                text: String(localized: "When an agent first uses a machine, OSMates asks you.", bundle: .module)
            ) {
                Button(String(localized: "Allow an Agent…", bundle: .module)) { allow() }
                    .buttonStyle(.glassProminent)
            }
        } else if waiting.isEmpty, groups.isEmpty, model.problem == nil {
            if let machine = model.machine, SearchQuery(search).isEmpty {
                MessagePage(
                    symbol: "person.badge.key",
                    title: String(
                        localized: "No Agent May Use \(AgentWords.machine(machine, names: names))",
                        bundle: .module),
                    text: String(localized: "The first time one asks, OSMates asks you.", bundle: .module)
                ) {
                    Button(String(localized: "Show All Machines", bundle: .module)) { model.machine = nil }
                }
            } else {
                ContentUnavailableView.search(text: search)
            }
        } else {
            list
        }
    }

    private var names: [VirtualMachineID: String] {
        model.permissions.machineNames
    }

    private var list: some View {
        List(selection: $selection.focusing($isFocused)) {
            if let problem = model.problem {
                ListHeading(String(localized: "Permissions May Be Out of Date", bundle: .module))
                OutdatedRow(problem: problem) { Task { await model.load() } }
                    .accessibilityIdentifier("agents.permissions.problem")
            }
            if !waiting.isEmpty {
                ListHeading(String(localized: "Waiting for You", bundle: .module))
                ForEach(waiting) { question in
                    QuestionRow(question: question) { host.answer(question) }
                        .tag(PermissionsModel.Selection.question(question.id))
                }
            }
            ForEach(groups) { group in
                ListHeading(AgentWords.name(group.known.client))
                rows(of: group)
            }
        }
        .pageList()
        .focused($isFocused)
        .contextMenu(forSelectionType: PermissionsModel.Selection.self) { items in
            menu(for: items.first)
        } primaryAction: { items in
            primary(items.first)
        }
        .onDeleteCommand {
            if let row = model.row(selection) { remove(row) }
        }
        .accessibilityLabel(Text("Permissions", bundle: .module))
        .accessibilityIdentifier("agents.permissions")
    }

    @ViewBuilder private func rows(of group: PermissionsModel.ClientGroup) -> some View {
        if group.rows.isEmpty {
            Text("Nothing allowed", bundle: .module)
                .foregroundStyle(.secondary)
                .padding(.vertical, 6)
                .tag(PermissionsModel.Selection.agent(group.id))
        }
        ForEach(group.rows) { row in
            PermissionRow(row: row, agent: group.known.client, names: names)
                .tag(PermissionsModel.Selection.row(row.id))
        }
    }

    @ViewBuilder private func menu(for selection: PermissionsModel.Selection?) -> some View {
        switch selection {
        case .question(let id)?:
            if let question = questions.first(where: { $0.id == id }) {
                Button(String(localized: "Answer…", bundle: .module)) { host.answer(question) }
            }
        case .row?:
            if let row = model.row(selection) {
                if model.canEdit(row) {
                    Button(String(localized: "Edit…", bundle: .module)) { edit(row) }
                }
                Button(String(localized: "Remove", bundle: .module)) { remove(row) }
            }
        case .agent?:
            EmptyView()
        case nil:
            Button(String(localized: "Allow an Agent…", bundle: .module)) { allow() }
        }
        if let agent = agentToAct(on: selection) {
            Divider()
            agentActions(agent)
        }
    }

    @ViewBuilder private func agentActions(_ agent: AgentClient) -> some View {
        Button(String(localized: "Allow This Agent…", bundle: .module)) {
            editing = EditorItem(editor: GrantEditor(for: agent))
        }
        .disabled(!PermissionsModel.isEditable(agent))
        .accessibilityIdentifier("agents.permissions.allowThis")
        Button(AgentWords.removeEverything(for: agent)) { removingAll = agent }
            .accessibilityIdentifier("agents.permissions.removeEverything")
    }

    private func primary(_ selection: PermissionsModel.Selection?) {
        switch selection {
        case .question(let id)?:
            if let question = questions.first(where: { $0.id == id }) { host.answer(question) }
        case .row?:
            if let row = model.row(selection), model.canEdit(row) { edit(row) }
        case .agent?, nil:
            break
        }
    }

    // A paired Mac's agent is that Mac's to allow.
    private func agentToAct(on selection: PermissionsModel.Selection?) -> AgentClient? {
        guard model.known(of: selection, among: questions) != nil else { return nil }
        return model.agent(of: selection, among: questions)
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            Button {
                allow()
            } label: {
                Label(String(localized: "Allow an Agent…", bundle: .module), systemImage: "plus")
            }
            .help(String(localized: "Allow an agent’s program to use a machine before it asks", bundle: .module))
            .accessibilityIdentifier("agents.permissions.allow")
            Button {
                if let row = model.row(selection) { edit(row) }
            } label: {
                Label(String(localized: "Edit…", bundle: .module), systemImage: "slider.horizontal.3")
            }
            .disabled(model.row(selection).map(model.canEdit) != true)
            .help(String(localized: "Change what the agent may do", bundle: .module))
            .accessibilityIdentifier("agents.permissions.edit")
            Button {
                if let row = model.row(selection) { remove(row) }
            } label: {
                Label(String(localized: "Remove", bundle: .module), systemImage: "minus")
            }
            .disabled(model.row(selection) == nil)
            .help(String(localized: "Take back what the agent may do", bundle: .module))
            .accessibilityIdentifier("agents.permissions.remove")
            Menu {
                if let agent = agentToAct(on: selection) {
                    agentActions(agent)
                }
            } label: {
                Label(String(localized: "Agent", bundle: .module), systemImage: "person.crop.circle")
            }
            .disabled(agentToAct(on: selection) == nil)
            .help(
                String(localized: "Allow the selected agent more, or remove everything it may do", bundle: .module)
            )
            .accessibilityIdentifier("agents.permissions.agent")
        }
        ToolbarItem(placement: .primaryAction) {
            MachineFilterPicker(
                machines,
                selection: Binding(get: { machines.choice(for: model.machine) }, set: { model.machine = $0.id }))
        }
    }

    private func allow() {
        editing = EditorItem(editor: GrantEditor())
    }

    private func edit(_ row: PermissionsModel.Row) {
        editing = model.editor(of: row).map(EditorItem.init)
    }

    private func remove(_ row: PermissionsModel.Row) {
        Task { await model.remove(row.id) }
    }
}

// A sheet's item: the editor as it opened.
public struct EditorItem: Identifiable {
    public let id = UUID()
    public let editor: GrantEditor

    public init(editor: GrantEditor) {
        self.editor = editor
    }
}

// What a list shows may be old: why, and Try Again.
struct OutdatedRow: View {
    let problem: any Error
    let reload: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            ExplanationView(Explanation(problem))
                .frame(maxWidth: .infinity, alignment: .leading)
            Button(String(localized: "Try Again", bundle: .module), action: reload)
                .controlSize(.large)
        }
        .padding(.vertical, 6)
    }
}

private struct QuestionRow: View {
    let question: WaitingQuestion
    let answer: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            ClientIcon(executable: question.question.client.executable)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: question.question.title(in: .app))
                    .font(.headline)
                if let mac = question.macName {
                    Text(verbatim: AgentWords.onMac(mac))
                        .foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Button(String(localized: "Answer…", bundle: .module), action: answer)
                .controlSize(.large)
                .accessibilityLabel(Text(verbatim: AgentWords.answer(question.question)))
                .accessibilityIdentifier("agents.permissions.answer")
        }
        .padding(.vertical, 6)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("agents.permissions.question")
    }
}

private struct PermissionRow: View {
    let row: PermissionsModel.Row
    let agent: AgentClient
    let names: [VirtualMachineID: String]

    var body: some View {
        ItemRow(symbol: symbol) {
            Text(verbatim: AgentWords.target(row.id.target, names: names))
        } detail: {
            Text(verbatim: AgentWords.access(row, by: agent))
        } control: {
            Text(verbatim: AgentWords.lasting(row.lasting))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.trailing)
        }
        .padding(.vertical, 6)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text(verbatim: AgentWords.target(row.id.target, names: names)))
        .accessibilityValue(
            Text(
                verbatim: [AgentWords.access(row, by: agent), AgentWords.lasting(row.lasting)]
                    .joined(separator: ", "))
        )
        .accessibilityIdentifier("agents.permissions.row")
    }

    private var symbol: String {
        switch row.id.target {
        case .newMachines: "macwindow.badge.plus"
        case .machine: "macwindow"
        case .folder: "folder"
        case .forward: "arrow.left.arrow.right"
        case .destination: "network"
        case .usb: "cable.connector"
        case .deletion: "trash"
        }
    }
}
