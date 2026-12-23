import Foundation
import OSMatesMobileApplication
import OSMatesMobileDomain
import Observation

@Observable
public final class SnapshotsModel {
    public enum Page: Hashable, Sendable {
        case loading
        case shown(SnapshotList)
        case failed(MacFailure)
    }

    public let reference: MachineReference
    public private(set) var page = Page.loading
    private var pictures: [String: Data] = [:]
    private let library: LibraryModel

    public init(_ reference: MachineReference, in library: LibraryModel) {
        self.reference = reference
        self.library = library
    }

    public var list: SnapshotList? { if case .shown(let list) = page { list } else { nil } }

    public func snapshot(_ id: String) -> MachineSnapshot? { list?.snapshots.first { $0.id == id } }

    public func png(of snapshot: MachineSnapshot) -> Data? { pictures[snapshot.id] }

    public func read() async {
        do throws(MacFailure) {
            page = .shown(
                try await library.library.read(reference.macID) { [id = reference.machineID] link throws(MacFailure) in
                    try await link.snapshots(of: id)
                })
        } catch {
            // What was read stays while the Mac is away.
            if !Task.isCancelled, list == nil { page = .failed(error) }
        }
    }

    // A snapshot's picture never changes.
    public func loadPicture(of snapshot: MachineSnapshot) async {
        guard snapshot.hasPicture, pictures[snapshot.id] == nil else { return }
        let picture = try? await library.library.read(reference.macID) {
            [id = reference.machineID] link throws(MacFailure) in
            try await link.picture(ofSnapshot: snapshot.id, of: id)
        }
        if let picture { pictures[snapshot.id] = picture.png }
    }

    public func rename(_ snapshot: MachineSnapshot, to name: String) async throws(MacFailure) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name != snapshot.title else { return }
        replace(
            try await library.library.read(reference.macID) { [id = reference.machineID] link throws(MacFailure) in
                try await link.rename(snapshot: snapshot.id, of: id, to: name)
            })
    }

    // Letting the Mac delete it by itself again needs a confirmation.
    public func keep(_ isKept: Bool, _ snapshot: MachineSnapshot, reason: String) async throws(MacFailure) {
        replace(
            try await library.library.confirming(reason, on: reference.macID) {
                [id = reference.machineID] link throws(MacFailure) in
                try await link.keep(isKept, snapshot: snapshot.id, of: id)
            })
    }

    private func replace(_ snapshot: MachineSnapshot) {
        guard var list, let index = list.snapshots.firstIndex(where: { $0.id == snapshot.id }) else { return }
        list.snapshots[index] = snapshot
        page = .shown(list)
    }
}
