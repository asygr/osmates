import OSMatesDomain
import OSMatesPresentation
import SwiftUI

// Allow an Agent…, Edit… and a machine's Settings share it. No button takes Return, so Return never grants; Escape
// cancels. A failure stays in the sheet (ADR-0107 point 4, ADR-0155 point 11).
public struct GrantEditorView: View {
    private let model: PermissionsModel
    // A machine's pane fixes the machine.
    private let fixedTarget: Bool
    // The folder Add Folder… chose, from the app's Open panel.
    private let chooseFolder: @MainActor () -> URL?
    // The executable's path Choose Program… chose, an app's own program for an app.
    private let chooseProgram: @MainActor () -> String?
    private let done: @MainActor () -> Void
    @State private var editor: GrantEditor
    @State private var isSaving = false

    public init(
        model: PermissionsModel, editor: GrantEditor, fixedTarget: Bool,
        chooseFolder: @escaping @MainActor () -> URL?, chooseProgram: @escaping @MainActor () -> String? = { nil },
        done: @escaping @MainActor () -> Void
    ) {
        self.model = model
        self.fixedTarget = fixedTarget
        self.chooseFolder = chooseFolder
        self.chooseProgram = chooseProgram
        self.done = done
        _editor = State(initialValue: editor)
    }

    // The Agent picker's items: an agent, a program chosen by its path, and Choose Program…, which opens a panel and
    // keeps what was chosen before when it is cancelled.
    private enum AgentChoice: Hashable {
        case agent(GrantEditor.Agent?)
        case chooseProgram
    }

    public var body: some View {
        SheetPage {
            PageTitle(title: title, lead: lead, font: .title2)
            if picksAgent || picksMachine {
                pickers
            }
            VStack(alignment: .leading, spacing: 12) {
                ScopeToggles(
                    offered: editor.offeredScopes, administrator: nil, scopes: scopes,
                    lasting: editor.isMixed ? editor.lasting : [:])
                if editor.target == .newMachines {
                    note(
                        String(
                            localized: "On new machines it may only create, clone and run throwaway machines.",
                            bundle: .module))
                }
            }
            if editor.values.scopes.contains(.hostTransfer) {
                folders
            }
            duration
        } notice: {
            if let problem = editor.problem {
                ExplanationView(AgentWords.editorProblem(problem, client: editor.client, target: targetName))
                    .accessibilityIdentifier("grant.problem")
            }
        } buttons: {
            Button(String(localized: "Cancel", bundle: .module), role: .cancel) { done() }
                .keyboardShortcut(.cancelAction)
            Button(saveTitle, role: editor.revokes ? .destructive : nil) { save() }
                .buttonStyle(.glassProminent)
                .disabled(!editor.canSave || isSaving)
                .accessibilityIdentifier("grant.save")
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("grant.sheet")
        .onChange(of: editor.agent) { editor = model.loaded(editor) }
        .onChange(of: editor.target) { editor = model.loaded(editor) }
    }

    private var picksAgent: Bool { editor.picksClient }
    private var picksMachine: Bool { editor.target == nil || (!fixedTarget && editor.picksClient) }

    // Who and where, once both are known and neither is picked here.
    private var title: String {
        if !picksAgent, !picksMachine, let client = editor.client {
            return AgentWords.editing(client, on: targetName)
        }
        return String(localized: "Allow an Agent", bundle: .module)
    }

    private var lead: String? {
        if !picksAgent, !editor.isNew {
            return String(localized: "What you turn off stops at its next call.", bundle: .module)
        }
        guard picksAgent else { return nil }
        return fixedTarget && editor.target != nil
            ? String(localized: "Choose what a program may do on \(targetName) before it asks.", bundle: .module)
            : String(localized: "Choose what a program may do on a machine before it asks.", bundle: .module)
    }

    private var saveTitle: String {
        if editor.revokes { return String(localized: "Revoke", bundle: .module) }
        return editor.isNew ? String(localized: "Allow", bundle: .module) : String(localized: "Save", bundle: .module)
    }

    private var targetName: String {
        editor.target.map { AgentWords.target($0, names: model.permissions.machineNames) } ?? ""
    }

    private var scopes: Binding<Set<AgentScope>> {
        Binding {
            editor.values.scopes
        } set: { scopes in
            for scope in editor.offeredScopes {
                editor.set(scope, scopes.contains(scope))
            }
        }
    }

    private var pickers: some View {
        Form {
            if picksAgent {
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
                    FormDetail(
                        String(localized: "OSMates reads its signature when you allow it.", bundle: .module))
                }
            }
            if picksMachine {
                Picker(String(localized: "Machine", bundle: .module), selection: $editor.target) {
                    Text("Choose…", bundle: .module).tag(PermissionTarget?.none)
                    ForEach(model.machines, id: \.id) { machine in
                        Text(verbatim: machine.name).tag(PermissionTarget?.some(.machine(machine.id)))
                    }
                    Text("New Machines", bundle: .module).tag(PermissionTarget?.some(.newMachines))
                }
                .accessibilityIdentifier("grant.target")
            }
        }
        .formStyle(.columns)
        .controlSize(.large)
    }

    private var agentChoice: Binding<AgentChoice> {
        Binding {
            .agent(editor.agent)
        } set: { choice in
            switch choice {
            case .agent(let agent):
                editor.agent = agent
            // After the menu closes, so the panel is not opened from within the picker's own event.
            case .chooseProgram:
                Task { @MainActor in
                    if let path = chooseProgram() {
                        editor.program = path
                    }
                }
            }
        }
    }

    // Rows by their folder's path, which the editor keeps once.
    private var folders: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Folders whose copies don’t ask", bundle: .module)
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
            ForEach(editor.values.folders, id: \.path) { folder in
                row(of: folder)
            }
            Button(String(localized: "Add Folder…", bundle: .module)) {
                if let url = chooseFolder() {
                    editor.add(folder: url.path(percentEncoded: false))
                }
            }
            .controlSize(.large)
            .accessibilityIdentifier("grant.addFolder")
            if editor.refolds, editor.copiesDuration == .day {
                note(
                    String(localized: "Copies with these folders last 24 hours from when you save.", bundle: .module))
            }
        }
    }

    private func row(of folder: FolderAllowance) -> some View {
        let path = AgentWords.macPath(folder.path)
        return HStack(spacing: 12) {
            Label {
                Text(verbatim: path)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            } icon: {
                Image(systemName: "folder")
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Toggle(
                isOn: Binding(
                    get: { editor.values.folders.first { $0.path == folder.path }?.readOnly ?? true },
                    set: { editor.setReadOnly($0, folder: folder.path) })
            ) {
                Text("Read only", bundle: .module)
            }
            .toggleStyle(.checkbox)
            .accessibilityLabel(Text("Read only, \(path)", bundle: .module))
            Button {
                editor.remove(folder: folder.path)
            } label: {
                Label(String(localized: "Remove", bundle: .module), systemImage: "minus.circle")
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)
            .accessibilityLabel(Text("Remove \(path)", bundle: .module))
        }
    }

    private var duration: some View {
        VStack(alignment: .leading, spacing: 6) {
            GrantDurationPicker(
                durations: editor.durations,
                duration: Binding(
                    get: { editor.values.duration }, set: { if let chosen = $0 { editor.values.duration = chosen } }),
                identifier: "grant.duration")
            if editor.isMixed {
                note(
                    String(
                        localized: "For what you turn on now. What it may do already keeps its own time.",
                        bundle: .module))
            } else if editor.values.duration == .day {
                note(String(localized: "24 hours counts from when you save.", bundle: .module))
            }
            if editor.sessionOnly {
                note(
                    String(
                        localized: "What it may do here lasts for its session; Save keeps it for the time chosen.",
                        bundle: .module))
            }
            if let kind = editor.client?.kind, let limit = AgentWords.limit(kind) {
                note(limit)
            }
        }
    }

    private func note(_ text: String) -> some View {
        Text(verbatim: text)
            .font(.callout)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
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
