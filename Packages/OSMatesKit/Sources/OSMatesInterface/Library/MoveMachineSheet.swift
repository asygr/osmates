import OSMatesDomain
import OSMatesPresentation
import SwiftUI

// Move to…: the volumes attached to this Mac, those no machine can go on with why, the room the copy needs, and for a
// macOS machine iCloud's sentence on a volume that can leave the Mac (ADR-0159, ADR-0132 point 6).
public struct MoveMachineSheet: View {
    private let entry: LibraryEntry
    private let volumes: [MachineVolume]
    private let size: () async -> UInt64?
    private let move: (MachineVolume) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var picked: MachineVolume.ID?
    @State private var needed: UInt64?

    public init(
        entry: LibraryEntry, volumes: [MachineVolume], size: @escaping () async -> UInt64?,
        move: @escaping (MachineVolume) -> Void
    ) {
        self.entry = entry
        self.volumes = volumes.filter(\.isAttached)
        self.size = size
        self.move = move
    }

    public var body: some View {
        SheetPage(width: SheetWidth.narrow) {
            PageTitle(
                title: String(localized: "Move “\(entry.name)”", bundle: .module),
                lead: String(localized: "It’s copied and checked before it leaves this disk.", bundle: .module),
                font: .title2)
            Form {
                LabeledContent {
                    ValueStack {
                        VolumePicker(
                            volumes: volumes, selection: Binding(get: { chosen?.id }, set: { picked = $0 }),
                            takes: { Self.takes($0, from: entry) }
                        ) {
                            Text("To", bundle: .module)
                        }
                        .labelsHidden()
                        .fixedSize()
                        .accessibilityIdentifier("move.volume")
                        if let chosen, let reason = reason(chosen) {
                            ProblemLabel(reason, severity: .error)
                        }
                        if let attach = VolumeWords.attachNote(volumes) {
                            FormDetail(attach)
                        }
                        if let note {
                            ProblemLabel(note, severity: .warning)
                                .accessibilityIdentifier("move.iCloud")
                        }
                    }
                } label: {
                    Text("To", bundle: .module)
                }
                LabeledContent {
                    ValueStack {
                        if let needed {
                            Text(verbatim: Formats.fileSize(needed))
                        }
                        FormDetail(
                            String(
                                localized: "Snapshots take their own room on the other volume.", bundle: .module))
                    }
                } label: {
                    Text("Needs", bundle: .module)
                }
            }
            .dialogForm()
        } buttons: {
            Button(String(localized: "Cancel", bundle: .module), role: .cancel) { dismiss() }
                .keyboardShortcut(.cancelAction)
            Button(String(localized: "Move", bundle: .module)) {
                guard let chosen else { return }
                dismiss()
                move(chosen)
            }
            .buttonStyle(.glassProminent)
            .keyboardShortcut(.defaultAction)
            .disabled(chosen.map { reason($0) != nil } ?? true)
            .accessibilityIdentifier("move.move")
        }
        .task { needed = await size() }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("library.moveSheet")
    }

    private var chosen: MachineVolume? {
        Self.choice(picked, in: volumes, from: entry)
    }

    private var note: String? {
        guard entry.system == .macOS, let configuration = entry.configuration, let chosen else { return nil }
        return MacICloud.moveNote(configuration, to: chosen, in: .app)
    }

    private func reason(_ volume: MachineVolume) -> String? {
        if Self.isCurrent(volume, of: entry) {
            return String(localized: "“\(entry.name)” is on “\(volume.name)” already.", bundle: .module)
        }
        return volume.refusalReason(in: .app)
    }

    static func isCurrent(_ volume: MachineVolume, of entry: LibraryEntry) -> Bool {
        entry.volumeID.map { $0 == volume.id } ?? volume.isStartup
    }

    static func takes(_ volume: MachineVolume, from entry: LibraryEntry) -> Bool {
        volume.refusal == nil && !isCurrent(volume, of: entry)
    }

    // The volume picked while it's attached, else the first it can go on, else the one it is on.
    static func choice(_ picked: MachineVolume.ID?, in volumes: [MachineVolume], from entry: LibraryEntry)
        -> MachineVolume?
    {
        let takers = volumes.filter { takes($0, from: entry) }
        return takers.first { $0.id == picked } ?? takers.first ?? volumes.first { isCurrent($0, of: entry) }
    }
}
