import OSMatesDomain
import OSMatesPresentation
import SwiftUI

// Allow an Agent… and Edit…. Nothing takes Return, so a habit never allows.
public struct GrantEditorView: View {
    private let model: PermissionsModel
    private let chooseFolder: @MainActor () -> URL?
    // The executable's path, an app's own program for an app.
    private let chooseProgram: @MainActor () -> String?
    private let done: @MainActor () -> Void
    @State private var editor: GrantEditor
    @State private var isSaving = false

    public init(
        model: PermissionsModel, editor: GrantEditor, chooseFolder: @escaping @MainActor () -> URL?,
        chooseProgram: @escaping @MainActor () -> String?, done: @escaping @MainActor () -> Void
    ) {
        self.model = model
        self.chooseFolder = chooseFolder
        self.chooseProgram = chooseProgram
        self.done = done
        _editor = State(initialValue: editor)
    }

    private enum AgentChoice: Hashable {
        case agent(GrantEditor.Agent?)
        case chooseProgram
    }

    private enum PlaceChoice: Hashable {
        case place(GrantEditor.Place?)
        case chooseFolder
    }

    public var body: some View {
        SheetPage(width: SheetWidth.narrow) {
            PageTitle(title: title, font: .title2)
            Form {
                if editor.isNew {
                    agent
                }
                if editor.picksPlace {
                    place
                } else if let target = editor.target {
                    LabeledContent(placeLabel) {
                        Text(verbatim: AgentWords.target(target, names: names))
                            .textSelection(.enabled)
                    }
                }
                access
                Picker(String(localized: "Duration", bundle: .module), selection: $editor.duration) {
                    ForEach(editor.durations, id: \.self) { duration in
                        Text(verbatim: duration.title(in: .app)).tag(duration)
                    }
                }
                .accessibilityIdentifier("grant.duration")
                if let limit = editor.client?.kind.limit(in: .app) {
                    FormDetail(limit)
                }
            }
            .formStyle(.columns)
            .controlSize(.large)
        } notice: {
            if let problem = editor.problem {
                ExplanationView(problem)
                    .accessibilityIdentifier("grant.problem")
            }
        } buttons: {
            Button(String(localized: "Cancel", bundle: .module), role: .cancel) { done() }
                .keyboardShortcut(.cancelAction)
            Button(editor.isNew ? AgentWords.allow : String(localized: "Save", bundle: .module)) { save() }
                .buttonStyle(.glassProminent)
                .disabled(editor.request == nil || isSaving)
                .accessibilityIdentifier("grant.save")
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("grant.sheet")
    }

    private var title: String {
        if !editor.isNew, let client = editor.client { return AgentWords.editing(client) }
        return String(localized: "Allow an Agent", bundle: .module)
    }

    private var names: [VirtualMachineID: String] {
        model.permissions.machineNames
    }

    @ViewBuilder private var agent: some View {
        Picker(String(localized: "Agent", bundle: .module), selection: agentChoice) {
            Text("Choose…", bundle: .module).tag(AgentChoice.agent(nil))
            ForEach(model.editableClients, id: \.client.key) { known in
                Text(verbatim: AgentWords.name(known.client)).tag(AgentChoice.agent(.known(known.client)))
            }
            if let program = editor.program {
                Text(verbatim: AgentWords.macPath(program)).tag(AgentChoice.agent(.program(program)))
            }
            Divider()
            Text("Choose Program…", bundle: .module).tag(AgentChoice.chooseProgram)
        }
        .accessibilityIdentifier("grant.client")
        if editor.program != nil {
            FormDetail(String(localized: "OSMates reads its signature when you allow it.", bundle: .module))
        }
    }

    private var place: some View {
        Picker(placeLabel, selection: placeChoice) {
            Text("Choose…", bundle: .module).tag(PlaceChoice.place(nil))
            ForEach(model.machines, id: \.id) { machine in
                Text(verbatim: machine.name).tag(PlaceChoice.place(.machine(machine.id)))
            }
            Divider()
            Text("New Machines", bundle: .module).tag(PlaceChoice.place(.newMachines))
            if case .folder(let path)? = editor.place {
                Text(verbatim: AgentWords.macPath(path)).tag(PlaceChoice.place(.folder(path)))
            }
            Text("Choose Folder…", bundle: .module).tag(PlaceChoice.chooseFolder)
        }
        .accessibilityIdentifier("grant.target")
    }

    private var placeLabel: String {
        switch editor.place {
        case .folder?: String(localized: "Folder", bundle: .module)
        case .machine?, .newMachines?, nil: String(localized: "Machine", bundle: .module)
        }
    }

    @ViewBuilder private var access: some View {
        switch editor.place {
        case .machine?:
            Picker(String(localized: "Access", bundle: .module), selection: $editor.viewOnly) {
                Text(verbatim: AgentWords.use).tag(false)
                Text(verbatim: AgentWords.viewOnly).tag(true)
            }
            .accessibilityIdentifier("grant.access")
            FormDetail(
                editor.viewOnly
                    ? String(localized: "It sees the machine and its files, and changes nothing.", bundle: .module)
                    : String(
                        localized: "It uses all of the machine, with the folders of this Mac the machine shares.",
                        bundle: .module))
        case .folder? where editor.isNew:
            Picker(String(localized: "Access", bundle: .module), selection: $editor.access) {
                ForEach(FolderAccess.allCases, id: \.self) { access in
                    Text(verbatim: AgentWords.access(access)).tag(access)
                }
            }
            .accessibilityIdentifier("grant.access")
            FormDetail(String(localized: "For every machine it uses.", bundle: .module))
        case .folder?:
            LabeledContent(String(localized: "Access", bundle: .module)) {
                Text(verbatim: AgentWords.access(editor.access))
            }
        case .newMachines?:
            FormDetail(
                String(localized: "It can use the machines it makes without asking again.", bundle: .module))
        case nil:
            EmptyView()
        }
    }

    private var agentChoice: Binding<AgentChoice> {
        Binding {
            .agent(editor.agent)
        } set: { choice in
            switch choice {
            case .agent(let agent): editor.agent = agent
            case .chooseProgram: afterMenu { if let path = chooseProgram() { editor.agent = .program(path) } }
            }
        }
    }

    private var placeChoice: Binding<PlaceChoice> {
        Binding {
            .place(editor.place)
        } set: { choice in
            switch choice {
            case .place(let place): editor.place = place
            case .chooseFolder:
                afterMenu {
                    if let url = chooseFolder() { editor.place = .folder(url.path(percentEncoded: false)) }
                }
            }
        }
    }

    // A panel opened from within the picker's own event would run in the menu's loop.
    private func afterMenu(_ body: @escaping @MainActor () -> Void) {
        Task { @MainActor in body() }
    }

    private func save() {
        isSaving = true
        Task {
            var saving = editor
            let saved = await model.save(&saving)
            editor = saving
            isSaving = false
            if saved {
                done()
            }
        }
    }
}
