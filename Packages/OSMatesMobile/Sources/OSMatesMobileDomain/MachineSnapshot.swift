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

    // What it was taken for, where nobody named it.
    public struct Occasion: Hashable, Sendable {
        public enum Kind: String, Hashable, Sendable, CaseIterable {
            case beforeAgentSession, beforeUndoingSession, beforeReverting, beforeProgramReverted, hourly, daily
            case scheduled, beforeOSMatesUpdate, beforeMacOSUpdate, beforeWindowsDrivers, beforeFirmwareUpdate
            case askedByAccount, checkpoint, receivedCheckpoint
        }

        public var kind: Kind
        // The agent, the snapshot, the version or the account, by the kind.
        public var subject: String?

        public init(_ kind: Kind, _ subject: String? = nil) {
            self.kind = kind
            self.subject = subject
        }
    }

    public var id: String
    // The name somebody gave it, or the Mac's words.
    public var title: String
    public var isNamed: Bool
    // Nil for a named one, and for an occasion of a newer Mac.
    public var occasion: Occasion?
    public var createdAt: Date
    public var contents: Contents
    public var origin: Origin
    // The Mac doesn't delete it by itself.
    public var isKept: Bool
    public var hasPicture: Bool
    public var reclaimableBytes: Int64?

    public init(
        id: String, title: String, isNamed: Bool = true, occasion: Occasion? = nil, createdAt: Date,
        contents: Contents = .disk,
        origin: Origin = .person, isKept: Bool = false, hasPicture: Bool = false, reclaimableBytes: Int64? = nil
    ) {
        self.id = id
        self.title = title
        self.isNamed = isNamed
        self.occasion = occasion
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
    // The machine runs, and a revert turns it off without shutting down.
    public var turnsOff: Bool

    public init(_ snapshots: [MachineSnapshot], savesFirst: SavedFirst = .disk, turnsOff: Bool = false) {
        self.snapshots = snapshots
        self.savesFirst = savesFirst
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
