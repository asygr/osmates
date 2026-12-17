import OSMatesDomain
import OSMatesPresentation
import SwiftUI

// Only OSMates' entry of each file shows, as the rest can hold secrets, and Connect writes only what the disclosure
// holds, which opens by itself when that changed (ADR-0107 point 2). Save and Disconnect are never the default button.
public struct ConnectSheet: View {
    @Environment(AgentAppsModel.self) private var model
    @State private var showsChanges = false

    public init() {}

    public var body: some View {
        if let sheet = model.sheet {
            SheetPage {
                PageTitle(title: AgentAppWords.title(sheet), lead: AgentAppWords.lead(sheet), font: .title2)
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier("agents.connect.title")
                if sheet.action != .disconnect {
                    tools(sheet)
                }
                if let plan = sheet.plan {
                    PlanView(sheet: sheet, plan: plan, showsChanges: $showsChanges)
                }
            } notice: {
                if let failure = sheet.failure {
                    ExplanationView(Explanation(failure))
                        .accessibilityIdentifier("agents.connect.failure")
                } else if sheet.replanned {
                    Notice(
                        symbol: "arrow.clockwise",
                        text: String(
                            localized:
                                "A file changed meanwhile, so nothing was written to it. This is the change now.",
                            bundle: .module),
                        identifier: "agents.connect.replanned")
                }
            } leading: {
                if sheet.phase != .ready {
                    WaitingSpinner(
                        label: sheet.phase == .applying
                            ? String(localized: "Writing the settings", bundle: .module)
                            : String(localized: "Reading the settings", bundle: .module))
                }
            } buttons: {
                Button(role: .cancel) {
                    model.cancel()
                } label: {
                    Text("Cancel", bundle: .module)
                }
                .keyboardShortcut(.cancelAction)
                .accessibilityIdentifier("agents.connect.cancel")
                applyButton(sheet)
                    .accessibilityIdentifier("agents.connect.apply")
            }
            .onChange(of: sheet.replanned) { _, replanned in
                if replanned { showsChanges = true }
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("agents.connect.sheet")
        }
    }

    private func tools(_ sheet: AgentAppsModel.Sheet) -> some View {
        ChoiceList(
            label: String(localized: "Tools", bundle: .module),
            choices: AgentProfile.ordered.map {
                ChoiceList.Choice(
                    id: $0, title: $0.title, detail: $0.detail, symbol: AgentAppWords.symbol($0),
                    identifier: "agents.connect.tools.\($0.rawValue)")
            },
            selection: Binding(
                get: { sheet.profile },
                set: { profile in
                    guard let profile else { return }
                    Task { await model.choose(profile) }
                })
        )
        .disabled(sheet.phase == .applying)
        .accessibilityIdentifier("agents.connect.tools")
    }

    @ViewBuilder private func applyButton(_ sheet: AgentAppsModel.Sheet) -> some View {
        switch sheet.action {
        case .connect:
            Button {
                Task { await model.apply() }
            } label: {
                Text("Connect", bundle: .module)
            }
            .buttonStyle(.glassProminent)
            .keyboardShortcut(.defaultAction)
            .disabled(!sheet.canApply || !model.canRegister)
        case .change:
            Button {
                Task { await model.apply() }
            } label: {
                Text("Save", bundle: .module)
            }
            .buttonStyle(.glassProminent)
            .disabled(!sheet.canApply || !model.canRegister)
        case .disconnect:
            Button(role: .destructive) {
                Task { await model.apply() }
            } label: {
                Text("Disconnect", bundle: .module)
            }
            .disabled(!sheet.canApply)
        }
    }
}

private struct PlanView: View {
    let sheet: AgentAppsModel.Sheet
    let plan: AgentAppPlan
    @Binding var showsChanges: Bool

    private var app: String { sheet.app.name }

    var body: some View {
        if let missing = plan.missing {
            terminal(
                Text(
                    "\(missing) was not found in the folders its installers use. Connect \(app) from Terminal, where your PATH finds it.",
                    bundle: .module))
        } else if plan.isEmpty {
            sheet.action == .disconnect
                ? Text("\(app) has no entry for OSMates.", bundle: .module)
                : Text("\(app) already uses these tools.", bundle: .module)
        }
        if !plan.isEmpty, plan.missing == nil {
            DisclosureGroup(isExpanded: $showsChanges) {
                VStack(alignment: .leading, spacing: 16) {
                    changes
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 8)
            } label: {
                Text(verbatim: AgentAppWords.changes(plan))
                    .accessibilityIdentifier("agents.connect.changes")
            }
        }
        if !sheet.app.locatedBy.isEmpty, plan.missing == nil, sheet.action != .disconnect {
            terminal(
                Text(
                    "If you set \(sheet.app.locatedBy.formatted(.list(type: .or))) for \(app), it reads its settings from another file. Connect it from Terminal instead.",
                    bundle: .module))
        }
        if !plan.isEmpty, plan.missing == nil {
            Text(verbatim: AgentAppWords.nextStep(sheet.app.nextStep, app: app))
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("agents.connect.nextStep")
        }
    }

    @ViewBuilder private var changes: some View {
        ForEach(plan.changes, id: \.self) { change in
            FileChange(change: change, showsFile: AgentAppWords.onlyFile(plan) == nil)
        }
        if !plan.removedFolders.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                Text("Deletes", bundle: .module)
                    .font(.headline)
                Code(text: plan.removedFolders.joined(separator: "\n"))
                FormDetail(String(localized: "\(app)’s copy of OSMates’ tools, which it makes again.", bundle: .module))
            }
        }
        if !plan.commands.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                if !plan.changes.isEmpty {
                    Text("Then OSMates runs", bundle: .module)
                        .font(.headline)
                }
                ForEach(plan.commands, id: \.self) { command in
                    Code(text: ShellWords.command(command))
                        .accessibilityIdentifier("agents.connect.command")
                }
            }
        }
    }

    private func terminal(_ why: Text) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            why
                .fixedSize(horizontal: false, vertical: true)
            Form {
                CopyableRow(
                    label: Text("Command", bundle: .module), text: sheet.terminalCommand,
                    identifier: "agents.connect.terminal")
            }
            .dialogForm()
        }
    }
}

// What leaves and what comes into OSMates' entry of a file, as plain lines, and where the file is copied first.
private struct FileChange: View {
    let change: AgentAppPlan.Change
    let showsFile: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if showsFile {
                Text(verbatim: change.file)
                    .font(.headline)
                    .textSelection(.enabled)
            }
            lines(of: .removed, Text("Removes", bundle: .module), identifier: "agents.connect.removes")
            lines(of: .added, Text("Adds", bundle: .module), identifier: "agents.connect.adds")
            FormDetail(
                change.backup.map {
                    String(
                        localized: "Only OSMates’ entry changes. The file is copied to \($0) first.", bundle: .module)
                } ?? String(localized: "Only OSMates’ entry changes.", bundle: .module))
        }
    }

    @ViewBuilder private func lines(of kind: AgentAppPlan.Line.Kind, _ title: Text, identifier: String) -> some View {
        let lines = change.lines.filter { $0.kind == kind }.map(\.text)
        if !lines.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                title
                Code(text: lines.joined(separator: "\n"))
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier(identifier)
        }
    }
}

private struct Code: View {
    let text: String

    var body: some View {
        Text(verbatim: text)
            .monospaced()
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
    }
}
