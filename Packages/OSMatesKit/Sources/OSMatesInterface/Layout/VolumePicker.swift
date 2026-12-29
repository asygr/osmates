import AppKit
import OSMatesDomain
import SwiftUI

// The attached volumes, one that takes no machine with why (ADR-0159).
struct VolumePicker<Label: View>: View {
    private let volumes: [MachineVolume]
    @Binding private var selection: MachineVolume.ID?
    private let takes: (MachineVolume) -> Bool
    private let label: Label

    init(
        volumes: [MachineVolume], selection: Binding<MachineVolume.ID?>,
        takes: @escaping (MachineVolume) -> Bool = { $0.refusal == nil }, @ViewBuilder label: () -> Label
    ) {
        self.volumes = volumes
        _selection = selection
        self.takes = takes
        self.label = label()
    }

    var body: some View {
        Picker(selection: $selection) {
            ForEach(volumes) { volume in
                Text(verbatim: volume.nameWithRefusal(in: .app))
                    .tag(Optional(volume.id))
                    .selectionDisabled(!takes(volume))
            }
        } label: {
            label
        }
    }
}

enum VolumeWords {
    // Nil once a drive that takes machines is attached.
    static func attachNote(_ volumes: [MachineVolume]) -> String? {
        guard !volumes.contains(where: { !$0.isStartup && $0.isAttached && $0.refusal == nil }) else { return nil }
        return String(localized: "To use another drive, attach one formatted as APFS.", bundle: .module)
    }
}

extension View {
    // Runs the action when a volume is attached, ejected or renamed while the view is shown.
    public func onVolumesChange(perform action: @escaping () async -> Void) -> some View {
        modifier(VolumeChanges(action: action))
    }
}

private struct VolumeChanges: ViewModifier {
    @State private var changes = 0
    let action: () async -> Void

    func body(content: Content) -> some View {
        let center = NSWorkspace.shared.notificationCenter
        content
            .onReceive(center.publisher(for: NSWorkspace.didMountNotification)) { _ in changes += 1 }
            .onReceive(center.publisher(for: NSWorkspace.didUnmountNotification)) { _ in changes += 1 }
            .onReceive(center.publisher(for: NSWorkspace.didRenameVolumeNotification)) { _ in changes += 1 }
            .task(id: changes) {
                guard changes > 0 else { return }
                await action()
            }
    }
}
