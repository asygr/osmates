import Foundation
import OSMatesDomain

// What roaming says of a roaming machine on this Mac (ADR-0260 points 11, 12, 18 and 24).
public protocol RoamingRuns: Sendable {
    // Throws where this Mac doesn't start it now: a fork, a park or move under way, or a write of one unresolved.
    func allowStart(_ machine: MachineConfiguration) async throws
    // Before its run, after which its disks are no seed until hashed again. A run on the engine marks the chunks it
    // changes from the marks this returns (ADR-0260 point 18).
    func noteRun(of machine: MachineConfiguration, marksChanges: Bool) async throws -> DiskChanges?
    // Throws what refuses a start of it before its pointer is read, by this Mac's record alone.
    func refuseElsewhere(_ machine: MachineConfiguration) async throws
    // Throws unless a clone may keep this parked copy's disks: its pointer is gone from the store.
    func allowSalvage(of machine: MachineConfiguration) async throws
    // Its pointer as this Mac last read it, without asking the store.
    func kept(_ machine: MachineConfiguration) async -> RoamingMachineStatus?
    // What osmatesd's status says of roaming, from what this Mac keeps.
    func serviceStatus() async -> RoamingServiceStatus
}

extension RoamingRuns {
    // A revert, a disk growth or a run that marks nothing.
    public func noteRun(of machine: MachineConfiguration) async throws {
        _ = try await noteRun(of: machine, marksChanges: false)
    }
}
