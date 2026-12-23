import OSMatesApplication
import OSMatesDomain
import OSMatesPresentation
import SwiftUI

struct TakeSnapshotSheet: View {
    let model: SnapshotsModel
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var includesMemory: Bool

    init(model: SnapshotsModel) {
        self.model = model
        _includesMemory = State(initialValue: MachineActions(model.condition).snapshotMemory.includesByDefault)
    }

    var body: some View {
        SheetPage(width: SheetWidth.narrow) {
            TakeSnapshotForm(
                name: $name, includesMemory: $includesMemory, machine: model.name, condition: model.condition,
                memorySize: model.memorySize, isNameTaken: isNameTaken)
        } buttons: {
            Button(String(localized: "Cancel", bundle: .module), role: .cancel) { dismiss() }
                .keyboardShortcut(.cancelAction)
            Button(String(localized: "Take Snapshot", bundle: .module), action: take)
                .buttonStyle(.glassProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(isNameTaken || !model.canTakeSnapshot)
                .accessibilityIdentifier("takeSnapshot.take")
        }
    }

    private func take() {
        let name = trimmed.isEmpty ? nil : trimmed
        let memory = includesMemory && MachineActions(model.condition).snapshotMemory.canInclude
        dismiss()
        Task { await model.takeSnapshot(named: name, includingMemory: memory) }
    }

    private var trimmed: String {
        name.trimmingCharacters(in: .whitespaces)
    }

    private var isNameTaken: Bool {
        !trimmed.isEmpty && model.isNameInUse(trimmed)
    }
}
