import OSMatesDomain
import OSMatesPresentation
import SwiftUI

// One field: Return renames, Escape cancels, a name another snapshot has shows under it (ADR-0155 point 10).
struct RenameSnapshotSheet: View {
    let model: SnapshotsModel
    let snapshot: SnapshotRecord
    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @FocusState private var focused: Bool

    init(model: SnapshotsModel, snapshot: SnapshotRecord) {
        self.model = model
        self.snapshot = snapshot
        _name = State(initialValue: snapshot.shownName)
    }

    var body: some View {
        SheetPage(width: SheetWidth.narrow) {
            PageTitle(
                title: String(localized: "Rename “\(snapshot.shownName)”", bundle: .module), font: .title2)
            Form {
                LabeledContent {
                    ValueStack {
                        TextField(text: $name, label: { Text("Name", bundle: .module) })
                            .labelsHidden()
                            .focused($focused)
                            .onSubmit(rename)
                            .accessibilityIdentifier("renameSnapshot.name")
                        if let problem {
                            ProblemLabel(problem, severity: .error)
                                .accessibilityIdentifier("renameSnapshot.problem")
                        }
                    }
                } label: {
                    Text("Name", bundle: .module)
                }
            }
            .dialogForm()
        } buttons: {
            Button(String(localized: "Cancel", bundle: .module), role: .cancel) { dismiss() }
                .keyboardShortcut(.cancelAction)
            Button(String(localized: "Rename", bundle: .module), action: rename)
                .buttonStyle(.glassProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(!canRename)
                .accessibilityIdentifier("renameSnapshot.rename")
        }
        .onAppear { focused = true }
    }

    private var canRename: Bool { !trimmed.isEmpty && problem == nil }

    // Return in the field too: typed at once after the name, it comes before the button is on again.
    private func rename() {
        guard canRename else { return }
        let name = trimmed
        dismiss()
        guard name != snapshot.shownName else { return }
        Task { await model.rename(snapshot, to: name) }
    }

    private var trimmed: String {
        name.trimmingCharacters(in: .whitespaces)
    }

    private var problem: String? {
        Self.problem(with: trimmed, of: snapshot, in: model)
    }

    // What keeps a name from being taken: another snapshot of the machine has it, or it is too long.
    static func problem(with name: String, of snapshot: SnapshotRecord, in model: SnapshotsModel) -> String? {
        if model.isNameInUse(name, besides: snapshot.id) {
            return String(localized: "Another snapshot of “\(model.name)” has this name.", bundle: .module)
        }
        if name.count > SnapshotRecord.maximumNameLength {
            return String(
                localized: "A name has at most \(SnapshotRecord.maximumNameLength) characters.", bundle: .module)
        }
        return nil
    }
}
