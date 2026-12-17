import OSMatesPresentation
import SwiftUI

// The machine window's Take Snapshot sheet, which the worker presents and closes.
public struct SnapshotSheetView: View {
    @Bindable var model: SnapshotSheetModel
    let machine: String
    let memorySize: UInt64?
    let cancel: () -> Void
    let take: () -> Void

    public init(
        model: SnapshotSheetModel, machine: String, memorySize: UInt64?, cancel: @escaping () -> Void,
        take: @escaping () -> Void
    ) {
        self.model = model
        self.machine = machine
        self.memorySize = memorySize
        self.cancel = cancel
        self.take = take
    }

    public var body: some View {
        SheetPage(width: SheetWidth.narrow) {
            TakeSnapshotForm(
                name: $model.name, includesMemory: $model.includesMemory, machine: machine,
                condition: model.condition, memorySize: memorySize, isNameTaken: model.isNameTaken
            )
            .disabled(model.isTaking)
        } leading: {
            if model.isTaking {
                WaitingSpinner(label: String(localized: "Taking Snapshot", bundle: .module))
            }
        } buttons: {
            Button(action: cancel) {
                Text("Cancel", bundle: .module)
            }
            .keyboardShortcut(.cancelAction)
            .disabled(!model.canCancel)
            Button(action: take) {
                Text("Take Snapshot", bundle: .module)
            }
            .buttonStyle(.glassProminent)
            .keyboardShortcut(.defaultAction)
            .disabled(!model.canTake)
            .accessibilityIdentifier("snapshot.take")
        }
    }
}
