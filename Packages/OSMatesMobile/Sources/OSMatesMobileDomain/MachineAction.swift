// What the Mac says can be done with a machine, whether it can be done now, and why not.
public struct MachineAction: Hashable, Sendable {
    public enum Kind: Hashable, Sendable {
        case start, startFromDisk, suspend, resume, restart, shutDown, forceStop
        case endSession, undoSession
        case takeSnapshot, takeSnapshotWithoutMemory, revert, deleteSnapshot
        case clone, rename, changeSettings, changeNetwork, growDisk, delete
        case openTerminal, acceptHostKeys, sendFiles, getFiles
        // One this version has no button for.
        case other(String)
    }

    public var kind: Kind
    public var isAvailable: Bool
    // The Mac asks for a proof that the person of this device is there.
    public var needsConfirmation: Bool
    public var problem: MacProblem?

    public init(_ kind: Kind, isAvailable: Bool = true, needsConfirmation: Bool = false, problem: MacProblem? = nil) {
        self.kind = kind
        self.isAvailable = isAvailable
        self.needsConfirmation = needsConfirmation
        self.problem = problem
    }
}

extension MachineSummary {
    // Nil when the machine doesn't offer it.
    public func action(_ kind: MachineAction.Kind) -> MachineAction? { actions.first { $0.kind == kind } }

    public func canDo(_ kind: MachineAction.Kind) -> Bool { action(kind)?.isAvailable == true }
}

public enum MacCapability: Hashable, Sendable {
    case createMachines, cloneMachines, snapshots, settings, files, terminal, recordings
}
