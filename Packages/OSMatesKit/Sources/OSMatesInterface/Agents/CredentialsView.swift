import AppKit
import OSMatesApplication
import OSMatesDomain
import OSMatesPresentation
import SwiftUI

// Only granting is off without OSMates Pro; osmatesd decides the rest, such as new hosts for a credential a machine
// holds (ADR-0164 point 12).
public struct CredentialsView: View {
    @Environment(AccountModel.self) private var account: AccountModel?
    @Environment(\.openURL) private var openURL
    @Environment(\.openWindow) private var openWindow
    @Environment(SettingsNavigation.self) private var settings: SettingsNavigation?
    private let model: CredentialsModel
    private let machines: [(id: VirtualMachineID, name: String)]
    @State private var selection: CredentialID?
    @State private var sheet: CredentialSheet?
    @State private var removing: CredentialSummary?
    @State private var revokingEverywhere: CredentialSummary?

    public init(model: CredentialsModel, machines: [(id: VirtualMachineID, name: String)]) {
        self.model = model
        self.machines = machines
    }

    public var body: some View {
        content
            .plainToolbar()
            .toolbar { toolbar }
            .sheet(item: $sheet) { sheet in
                Group {
                    switch sheet.kind {
                    case .editor(let editor):
                        CredentialEditorView(model: model, editor: editor, perform: perform) { self.sheet = nil }
                    case .grant(let editor):
                        CredentialGrantView(model: model, editor: editor, machines: machines, perform: perform) {
                            self.sheet = nil
                        }
                    }
                }
                .presentationSizing(.fitted)
            }
            .alert(
                isPresented: Binding(get: { model.failure != nil }, set: { if !$0 { model.failure = nil } }),
                error: model.failure.map {
                    RecoverableFailure(
                        title: CredentialWords.failureTitle($0), error: $0.error,
                        performing: CredentialWords.performed
                    )
                }
            ) { failure in
                Button(String(localized: "OK", bundle: .module), role: .cancel) {}
                    .keyboardShortcut(.defaultAction)
                ForEach(failure.actions, id: \.self) { action in
                    Button(action.title()) { perform(action) }
                }
            } message: { failure in
                Text(verbatim: failure.recoverySuggestion ?? "")
            }
            .confirmationDialog(
                removing.map(CredentialWords.removeQuestion) ?? "",
                isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } })
            ) {
                Button(String(localized: "Remove", bundle: .module), role: .destructive) {
                    if let credential = removing {
                        Task { await model.remove(credential.id) }
                    }
                }
                Button(String(localized: "Cancel", bundle: .module), role: .cancel) {}
            } message: {
                Text(verbatim: removing.map(CredentialWords.removeMessage) ?? "")
            }
            .confirmationDialog(
                revokingEverywhere.map(CredentialWords.revokeEverywhereQuestion) ?? "",
                isPresented: Binding(get: { revokingEverywhere != nil }, set: { if !$0 { revokingEverywhere = nil } })
            ) {
                Button(String(localized: "Revoke on Every Machine", bundle: .module), role: .destructive) {
                    if let credential = revokingEverywhere {
                        Task { await model.revokeEverywhere(credential.id) }
                    }
                }
                Button(String(localized: "Cancel", bundle: .module), role: .cancel) {}
            } message: {
                Text(verbatim: CredentialWords.revokeEverywhereMessage)
            }
            // A row removed elsewhere leaves nothing selected for the toolbar to act on.
            .onChange(of: model.credentials) {
                if let shown = selection, model.credential(shown) == nil {
                    selection = nil
                }
            }
    }

    // Granting is off while the edition leaves it out; osmatesd's gate still decides (ADR-0164 point 18).
    private var requirement: EditionRequirement? {
        account?.requirement(for: .proxyCredentials, isOn: false)
    }

    private var listed: [CredentialSummary] {
        model.listed(matching: model.search)
    }

    private var machineName: String? {
        model.machine.map { id in
            machines.first { $0.id == id }?.name
                ?? model.credentials.flatMap(\.grants).first { $0.machineID == id }?.machine ?? id.description
        }
    }

    @ViewBuilder private var content: some View {
        if !model.isLoaded {
            if let problem = model.problem {
                BackgroundServiceUnavailableView(.notResponding(Explanation(problem))) {
                    Button(BackgroundServiceWords.title(of: .reconnect)) { Task { await model.load() } }
                        .buttonStyle(.glassProminent)
                }
            } else {
                ProgressView(String(localized: "Loading Credentials", bundle: .module))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        } else if model.credentials.isEmpty, model.problem == nil {
            MessagePage(
                symbol: "key", title: String(localized: "No Credentials", bundle: .module),
                text: String(
                    localized:
                        "Add a token or password for a service. A machine you grant it to holds only a placeholder.",
                    bundle: .module)
            ) {
                Button(String(localized: "Add Credential…", bundle: .module)) { add() }
                    .buttonStyle(.glassProminent)
                    .accessibilityIdentifier("agents.credentials.addFirst")
            }
        } else if listed.isEmpty, model.problem == nil {
            if let machineName, SearchQuery(model.search).isEmpty {
                MessagePage(
                    symbol: "key", title: CredentialWords.noneGranted(to: machineName),
                    text: String(
                        localized: "Show all machines, select a credential and click Grant… to give it to this one.",
                        bundle: .module)
                ) {
                    Button(String(localized: "Show All Machines", bundle: .module)) { model.machine = nil }
                }
            } else {
                ContentUnavailableView.search(text: model.search)
            }
        } else {
            list
        }
    }

    private var list: some View {
        List(selection: $selection) {
            if let problem = model.problem {
                ListHeading(String(localized: "Credentials May Be Out of Date", bundle: .module))
                OutdatedRow(problem: problem) { Task { await model.load() } }
                    .accessibilityIdentifier("agents.credentials.problem")
            }
            ForEach(listed, id: \.id) { credential in
                CredentialRow(
                    credential: credential, rows: model.rows(of: credential),
                    grant: requirement == nil ? { grant(credential.id) } : nil)
            }
            if let requirement {
                EditionRequirementView(
                    requirement, identifier: "agents.credentials", text: CredentialWords.grantingRequiresPro
                )
                .padding(.vertical, 6)
            }
        }
        .pageList()
        .contextMenu(forSelectionType: CredentialID.self) { items in
            if let id = items.first {
                actions(on: id)
            } else {
                Button(String(localized: "Add Credential…", bundle: .module)) { add() }
            }
        } primaryAction: { items in
            if let id = items.first { change(id) }
        }
        .accessibilityLabel(Text("Credentials", bundle: .module))
        .accessibilityIdentifier("agents.credentials")
    }

    // The machines it is granted to, of those the Machine picker leaves.
    private func grants(of id: CredentialID?) -> [CredentialsModel.GrantRow] {
        listed.first { $0.id == id }.map(model.rows(of:)) ?? []
    }

    @ViewBuilder private func actions(on id: CredentialID) -> some View {
        Button(String(localized: "Change…", bundle: .module)) { change(id) }
            .accessibilityIdentifier("agents.credentials.change")
        Button(String(localized: "Grant to a Machine…", bundle: .module)) { grant(id) }
            .disabled(requirement != nil)
        ForEach(grants(of: id)) { row in
            Menu(CredentialWords.machineMenu(of: row)) {
                Button(String(localized: "Grant Again…", bundle: .module)) { grant(id, machine: row.grant.machineID) }
                    .disabled(requirement != nil)
                Button(String(localized: "Copy Placeholder", bundle: .module)) { copy(row.grant.placeholder) }
                Divider()
                Button(String(localized: "Revoke", bundle: .module)) { revoke(row) }
            }
        }
        Divider()
        Button(String(localized: "Revoke on Every Machine…", bundle: .module)) {
            revokingEverywhere = model.credential(id)
        }
        .disabled(model.credential(id)?.grants.isEmpty != false)
        .accessibilityIdentifier("agents.credentials.revokeEverywhere")
        Button(String(localized: "Remove…", bundle: .module)) { removing = model.credential(id) }
            .accessibilityIdentifier("agents.credentials.remove")
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            Button {
                add()
            } label: {
                Label(String(localized: "Add Credential…", bundle: .module), systemImage: "plus")
            }
            .help(String(localized: "Add a token or password, which stays in your Keychain", bundle: .module))
            .accessibilityIdentifier("agents.credentials.add")
            Button {
                if let selection { grant(selection) }
            } label: {
                Label(String(localized: "Grant…", bundle: .module), systemImage: "checkmark.circle")
            }
            .disabled(selection == nil || requirement != nil)
            .help(String(localized: "Grant the selected credential to a machine", bundle: .module))
            .accessibilityIdentifier("agents.credentials.grant")
            revokeItem
            Menu {
                if let selection {
                    actions(on: selection)
                }
            } label: {
                Label(String(localized: "Credential", bundle: .module), systemImage: "ellipsis.circle")
            }
            .disabled(selection == nil)
            .help(String(localized: "Change, revoke everywhere or remove the selected credential", bundle: .module))
            .accessibilityIdentifier("agents.credentials.menu")
        }
        ToolbarItem(placement: .primaryAction) {
            let filter = model.machineFilter(library: machines)
            MachineFilterPicker(
                filter, selection: Binding(get: { filter.choice(for: model.machine) }, set: { model.machine = $0.id }))
        }
    }

    // One machine's grant goes at once; of several, the menu asks which.
    @ViewBuilder private var revokeItem: some View {
        let rows = grants(of: selection)
        Group {
            if rows.count > 1 {
                Menu {
                    ForEach(rows) { row in
                        Button(CredentialWords.revoke(on: row.grant.machine)) { revoke(row) }
                    }
                } label: {
                    revokeLabel
                }
            } else {
                Button {
                    rows.first.map(revoke)
                } label: {
                    revokeLabel
                }
                .disabled(rows.isEmpty)
            }
        }
        .help(String(localized: "Revoke the selected credential on a machine", bundle: .module))
        .accessibilityIdentifier("agents.credentials.revoke")
    }

    private var revokeLabel: some View {
        Label(String(localized: "Revoke", bundle: .module), systemImage: "minus.circle")
    }

    private func revoke(_ row: CredentialsModel.GrantRow) {
        Task { await model.revoke(row.credential.id, on: row.grant.machineID) }
    }

    private func add() {
        sheet = CredentialSheet(kind: .editor(CredentialEditor()))
    }

    private func change(_ id: CredentialID) {
        if let editor = model.editor(changing: id) {
            sheet = CredentialSheet(kind: .editor(editor))
        }
    }

    private func grant(_ id: CredentialID, machine: VirtualMachineID? = nil) {
        sheet = CredentialSheet(kind: .grant(model.grantEditor(credential: id, machine: machine)))
    }

    private func copy(_ placeholder: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(placeholder, forType: .string)
    }

    private func perform(_ action: RecoveryAction) {
        switch action {
        case .openPage(let link): openURL(link.url)
        case .accountSettings: SettingsNavigation.show(.account, in: settings, with: openWindow)
        default: break
        }
    }
}

struct CredentialSheet: Identifiable {
    enum Kind {
        case editor(CredentialEditor)
        case grant(CredentialGrantEditor)
    }

    let id = UUID()
    let kind: Kind
}

// Where it is used, and the machines that hold it with how long each does; with none, Grant….
private struct CredentialRow: View {
    let credential: CredentialSummary
    let rows: [CredentialsModel.GrantRow]
    let grant: (() -> Void)?

    // Machines that hold it equally long share a line.
    private var holders: [(machines: String, summary: String)] {
        var summaries: [String] = []
        var machines: [String: [String]] = [:]
        for row in rows {
            let summary = CredentialWords.summary(of: row)
            if machines[summary] == nil { summaries.append(summary) }
            machines[summary, default: []].append(row.grant.machine)
        }
        return summaries.map { (machines[$0, default: []].formatted(.list(type: .and)), $0) }
    }

    private var value: String {
        let held = holders.map { "\($0.machines), \($0.summary)" }
        return
            ([CredentialWords.line(of: credential)] + credential.uses.map(CredentialWords.use)
            + (held.isEmpty ? [CredentialWords.notGranted] : held))
            .joined(separator: ", ")
    }

    var body: some View {
        ItemRow(symbol: "key") {
            Text(verbatim: credential.name)
        } detail: {
            Text(verbatim: CredentialWords.line(of: credential))
                .help(credential.uses.map(CredentialWords.use).joined(separator: "\n"))
        } control: {
            if rows.isEmpty {
                if let grant {
                    Button(String(localized: "Grant…", bundle: .module), action: grant)
                        .accessibilityLabel(Text(verbatim: CredentialWords.grant(credential.name)))
                        .accessibilityIdentifier("agents.credentials.grantRow")
                } else {
                    Text(verbatim: CredentialWords.notGranted)
                        .foregroundStyle(.secondary)
                }
            } else {
                VStack(alignment: .trailing, spacing: 2) {
                    ForEach(holders, id: \.summary) { holder in
                        Text(verbatim: holder.machines)
                        Text(verbatim: holder.summary)
                            .foregroundStyle(.secondary)
                    }
                }
                .multilineTextAlignment(.trailing)
            }
        }
        .padding(.vertical, 6)
        .accessibilityElement(children: rows.isEmpty && grant != nil ? .contain : .combine)
        .accessibilityLabel(Text(verbatim: credential.name))
        .accessibilityValue(Text(verbatim: value))
        .accessibilityIdentifier("agents.credentials.row")
    }
}
