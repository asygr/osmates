// Something the person asks a Mac to do.
public enum MacOrder: Hashable, Sendable {
    case machine(String, MachineOrder)
    case create(NewMachine)
    case resumeCreation(String)
    // Whether the person saw it going on, or stopped.
    case deleteCreation(String, wasRunning: Bool)
    case cancelJob(String)
}

public enum MachineOrder: Hashable, Sendable {
    case start, startFromDisk, suspend, resume, restart, shutDown, forceStop, endSession
    // How many snapshots the person was told go too.
    case delete(snapshotCount: Int)
    case clone(CloneOrder)
    // The snapshot the person was shown.
    case undoSession(snapshotID: String)
    // With the password the Mac keeps. `isLocked` when the person sees the lock screen.
    case signIn(isLocked: Bool)
    case takeSnapshot(name: String?, includesMemory: Bool, acceptsStall: Bool)
    case revert(snapshotID: String, savesFirst: SavedFirst)
    case deleteSnapshot(String, acceptsStall: Bool)
    case growDisk(to: Int64)
}

public struct CloneOrder: Hashable, Sendable {
    public var name: String
    public var snapshotID: String?
    // The person was told what a new TPM costs, or how long the machine stands still.
    public var replacesTPM: Bool
    public var acceptsStall: Bool

    public init(name: String, snapshotID: String? = nil, replacesTPM: Bool = false, acceptsStall: Bool = false) {
        self.name = name
        self.snapshotID = snapshotID
        self.replacesTPM = replacesTPM
        self.acceptsStall = acceptsStall
    }
}

public enum OrderAnswer: Hashable, Sendable {
    case job(MacJob)
    case creation(Creation)
    case done
}
