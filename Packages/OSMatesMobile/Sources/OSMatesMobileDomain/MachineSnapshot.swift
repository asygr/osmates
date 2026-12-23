import Foundation

public struct MachineSnapshot: Hashable, Sendable, Identifiable {
    public enum Contents: Hashable, Sendable {
        case disk, diskAndMemory, diskAfterPowerCut
        case other(String)
    }

    public enum Origin: Hashable, Sendable {
        case person, agent, agentSession, guest, schedule, beforeRevert, beforeUpdate, beforeDrivers
        case beforeSystemUpdate, move
        case other(String)
    }

    public var id: String
    // The name somebody gave it, or the Mac's words.
    public var title: String
    public var isNamed: Bool
    public var createdAt: Date
    public var contents: Contents
    public var origin: Origin
    // The Mac doesn't delete it by itself.
    public var isKept: Bool
    public var hasPicture: Bool
    public var reclaimableBytes: Int64?

    public init(
        id: String, title: String, isNamed: Bool = true, createdAt: Date, contents: Contents = .disk,
        origin: Origin = .person, isKept: Bool = false, hasPicture: Bool = false, reclaimableBytes: Int64? = nil
    ) {
        self.id = id
        self.title = title
        self.isNamed = isNamed
        self.createdAt = createdAt
        self.contents = contents
        self.origin = origin
        self.isKept = isKept
        self.hasPicture = hasPicture
        self.reclaimableBytes = reclaimableBytes
    }
}

// What is saved before a machine goes back.
public enum SavedFirst: Hashable, Sendable {
    case nothing, disk, diskAndMemory
    case other(String)
}

public struct SnapshotList: Hashable, Sendable {
    public var snapshots: [MachineSnapshot]
    public var savesFirst: SavedFirst
    // Why nothing would be saved.
    public var savesFirstProblem: MacProblem?
    // The machine runs, and a revert turns it off without shutting down.
    public var turnsOff: Bool

    public init(
        _ snapshots: [MachineSnapshot], savesFirst: SavedFirst = .disk, savesFirstProblem: MacProblem? = nil,
        turnsOff: Bool = false
    ) {
        self.snapshots = snapshots
        self.savesFirst = savesFirst
        self.savesFirstProblem = savesFirstProblem
        self.turnsOff = turnsOff
    }
}

// What undoing the last agent session returns to.
public struct SessionUndo: Hashable, Sendable {
    public var snapshotID: String
    public var agent: String
    public var returnsTo: Date
    public var savesFirst: SavedFirst
    // The machine runs, and is turned off without shutting down.
    public var turnsOff: Bool
    public var copiedFiles: Bool

    public init(
        snapshotID: String, agent: String, returnsTo: Date, savesFirst: SavedFirst = .disk, turnsOff: Bool = false,
        copiedFiles: Bool = false
    ) {
        self.snapshotID = snapshotID
        self.agent = agent
        self.returnsTo = returnsTo
        self.savesFirst = savesFirst
        self.turnsOff = turnsOff
        self.copiedFiles = copiedFiles
    }
}
