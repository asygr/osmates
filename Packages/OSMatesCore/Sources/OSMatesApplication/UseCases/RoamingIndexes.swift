import Foundation
import OSMatesDomain
import Synchronization

// The index of each machine's last checkpoint, sent or received, with the mark of a run. An index stands without the
// mark only while the bundle's disks are exactly its checkpoint's, and durable (ADR-0260 point 18).
public final class RoamingIndexes: Sendable {
    private struct State {
        var changes: [VirtualMachineID: Int] = [:]
        // The changes counted when the disks were exactly the checkpoint whose index comes next. Lost with osmatesd,
        // which leaves the mark.
        var exact: [VirtualMachineID: Int] = [:]
    }

    private let files: any RoamingIndexFiles
    private let state = Mutex(State())
    let turns = KeyedTurnQueue<VirtualMachineID>()

    public init(files: any RoamingIndexFiles) {
        self.files = files
    }

    // Before anything that changes the disks. Counted before its turn: an index written meanwhile leaves the mark, or
    // takes it away before this one goes there.
    public func noteChange(of machine: VirtualMachineID) async throws {
        _ = try await countChange(of: machine)
    }

    private func countChange(of machine: VirtualMachineID) async throws -> Int {
        let count = state.withLock { state in
            state.changes[machine, default: 0] += 1
            return state.changes[machine]
        }
        await turns.take(machine)
        defer { turns.pass(machine) }
        try await files.setRun(true, of: machine)
        return count ?? 0
    }

    // Heard in the step that takes the snapshot of the checkpoint whose index comes next.
    public func noteCheckpoint(of machine: VirtualMachineID, isExact: Bool) {
        state.withLock { $0.exact[machine] = isExact ? $0.changes[machine, default: 0] : nil }
    }

    // The mark is written before the received disks take the bundle's place.
    public nonisolated(nonsending) func replaceDisks(of machine: VirtualMachineID, _ replace: () async throws -> Void)
        async throws
    {
        let change = try await countChange(of: machine)
        try await replace()
        state.withLock { $0.exact[machine] = change }
    }

    public func setIndex(_ index: RoamingIndex?, of machine: VirtualMachineID) async throws {
        await turns.take(machine)
        defer { turns.pass(machine) }
        guard let index else { return try await files.setIndex(nil, of: machine) }
        let isExact = state.withLock { state in
            state.exact.removeValue(forKey: machine).map { $0 == state.changes[machine, default: 0] } ?? false
        }
        guard isExact else {
            try await files.setRun(true, of: machine)
            return try await files.setIndex(index, of: machine)
        }
        try await files.synchronizeDisks(of: machine)
        try await files.setIndex(index, of: machine)
        try await files.setRun(false, of: machine)
    }
}
