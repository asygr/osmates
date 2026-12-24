import Foundation

// A machine as a device reads it: what the document's operations about machines need, and no path of this Mac. Every
// raw value is the document's own word (docs/remote-protocol.md).
public struct ServedSummary: Codable, Hashable, Sendable {
    public enum State: String, Codable, Hashable, Sendable, CaseIterable {
        case starting, waitingToStart, running, paused, stopping, off, failed, suspended, offline
    }

    public enum System: String, Codable, Hashable, Sendable, CaseIterable {
        case linux, macOS, windows, freeBSD

        public init(_ system: GuestOperatingSystem) {
            switch system {
            case .linux: self = .linux
            case .macOS: self = .macOS
            case .windows: self = .windows
            case .freeBSD: self = .freeBSD
            }
        }
    }

    public struct Agent: Codable, Hashable, Sendable {
        public var name: String
        public var isPaused: Bool
        public var sessionID: String?
        public var since: Date?

        public init(name: String, isPaused: Bool, sessionID: String? = nil, since: Date? = nil) {
            self.name = name
            self.isPaused = isPaused
            self.sessionID = sessionID
            self.since = since
        }
    }

    public struct Place: Codable, Hashable, Sendable {
        public enum Kind: String, Codable, Hashable, Sendable, CaseIterable {
            case thisMac, otherMac, parked, leaving, arriving, preparing, missing
        }

        public var kind: Kind
        public var title: String
        public var macName: String?
        public var since: Date?

        public init(_ kind: Kind, title: String, macName: String? = nil, since: Date? = nil) {
            self.kind = kind
            self.title = title
            self.macName = macName
            self.since = since
        }
    }

    public var id: VirtualMachineID
    public var name: String
    public var state: State
    public var stateTitle: String?
    public var stateProblem: ServedProblem?
    public var system: System?
    public var systemTitle: String?
    public var cpuCount: Int?
    public var memorySize: UInt64?
    public var diskSize: UInt64?
    public var isTemplate: Bool
    public var isTemporary: Bool
    public var agent: Agent?
    public var jobs: [JobID]
    public var place: Place?
    public var actions: [ServedAction]

    public init(
        id: VirtualMachineID, name: String, state: State, stateTitle: String? = nil, stateProblem: ServedProblem? = nil,
        system: System? = nil, systemTitle: String? = nil, cpuCount: Int? = nil, memorySize: UInt64? = nil,
        diskSize: UInt64? = nil, isTemplate: Bool = false, isTemporary: Bool = false, agent: Agent? = nil,
        jobs: [JobID] = [], place: Place? = nil, actions: [ServedAction] = []
    ) {
        self.id = id
        self.name = name
        self.state = state
        self.stateTitle = stateTitle
        self.stateProblem = stateProblem
        self.system = system
        self.systemTitle = systemTitle
        self.cpuCount = cpuCount
        self.memorySize = memorySize
        self.diskSize = diskSize
        self.isTemplate = isTemplate
        self.isTemporary = isTemporary
        self.agent = agent
        self.jobs = jobs
        self.place = place
        self.actions = actions
    }
}

// One thing a machine can be told to do. Which caller may, and whether with a confirmation, is the document's.
public struct ServedAction: Codable, Hashable, Sendable {
    public enum Kind: String, Codable, Hashable, Sendable, CaseIterable {
        case open, start, startFromDisk, suspend, resume, restart, shutDown, forceStop
        case takeControl, returnControl, endSession, undoSession
        case takeSnapshot, takeSnapshotWithoutMemory, revert, deleteSnapshot
        case clone, rename, changeSettings, changeNetwork, growDisk, delete, move, takeBack
        case openTerminal, acceptHostKeys, sendFiles, getFiles, readClipboard, writeClipboard
    }

    public var kind: Kind
    // Why not now.
    public var problem: ServedProblem?

    public init(_ kind: Kind, _ problem: ServedProblem? = nil) {
        self.kind = kind
        self.problem = problem
    }
}

public struct ServedMachine: Codable, Hashable, Sendable {
    public struct Display: Codable, Hashable, Sendable {
        public var number: Int
        public var width: Int
        public var height: Int
        public var isPrimary: Bool

        public init(number: Int, width: Int, height: Int, isPrimary: Bool) {
            self.number = number
            self.width = width
            self.height = height
            self.isPrimary = isPrimary
        }
    }

    public struct Guest: Codable, Hashable, Sendable {
        public enum AgentState: String, Codable, Hashable, Sendable, CaseIterable {
            case missing, starting, running, outdated
        }

        public var agent: AgentState
        public var userName: String?
        public var isLocked: Bool?
        public var version: String?
        public var growth: ServedProblem?

        public init(
            agent: AgentState, userName: String? = nil, isLocked: Bool? = nil, version: String? = nil,
            growth: ServedProblem? = nil
        ) {
            self.agent = agent
            self.userName = userName
            self.isLocked = isLocked
            self.version = version
            self.growth = growth
        }
    }

    public struct Folder: Codable, Hashable, Sendable {
        public var name: String
        public var isReadOnly: Bool

        public init(name: String, isReadOnly: Bool) {
            self.name = name
            self.isReadOnly = isReadOnly
        }
    }

    public struct USBDevice: Codable, Hashable, Sendable {
        public var name: String
        public var isAttached: Bool?

        public init(name: String, isAttached: Bool? = nil) {
            self.name = name
            self.isAttached = isAttached
        }
    }

    public struct Hardware: Codable, Hashable, Sendable {
        public var folders: [Folder]
        public var usbDevices: [USBDevice]
        public var camera: Bool?
        public var microphone: Bool?
        public var secureBoot: Bool?
        public var tpm: Bool?
        public var nestedVirtualization: Bool?

        public init(
            folders: [Folder] = [], usbDevices: [USBDevice] = [], camera: Bool? = nil, microphone: Bool? = nil,
            secureBoot: Bool? = nil, tpm: Bool? = nil, nestedVirtualization: Bool? = nil
        ) {
            self.folders = folders
            self.usbDevices = usbDevices
            self.camera = camera
            self.microphone = microphone
            self.secureBoot = secureBoot
            self.tpm = tpm
            self.nestedVirtualization = nestedVirtualization
        }
    }

    public enum StopWarning: String, Codable, Hashable, Sendable, CaseIterable {
        case losesUnsavedWork, breaksShutdown, breaksUpdate
    }

    public var summary: ServedSummary
    public var displays: [Display]
    public var guest: Guest
    public var hardware: Hardware
    public var snapshotCount: Int
    // Its keyboard has every key, and not only those of Apple's.
    public var hasEveryKey: Bool
    public var lastStep: ServedStep?
    public var forceStopWarning: StopWarning?

    public init(
        summary: ServedSummary, displays: [Display], guest: Guest, hardware: Hardware, snapshotCount: Int,
        hasEveryKey: Bool = false, lastStep: ServedStep? = nil, forceStopWarning: StopWarning? = nil
    ) {
        self.summary = summary
        self.displays = displays
        self.guest = guest
        self.hardware = hardware
        self.snapshotCount = snapshotCount
        self.hasEveryKey = hasEveryKey
        self.lastStep = lastStep
        self.forceStopWarning = forceStopWarning
    }
}

public struct ServedUsage: Codable, Hashable, Sendable {
    public var disk: UInt64
    public var used: UInt64
    public var snapshots: UInt64?

    public init(disk: UInt64, used: UInt64, snapshots: UInt64? = nil) {
        self.disk = disk
        self.used = used
        self.snapshots = snapshots
    }
}

public struct ServedPicture: Codable, Hashable, Sendable {
    public var png: Data
    public var takenAt: Date?

    public init(png: Data, takenAt: Date? = nil) {
        self.png = png
        self.takenAt = takenAt
    }
}

// What an agent, a person or OSMates did with a machine, from the trail.
public struct ServedStep: Codable, Hashable, Sendable {
    public enum Actor: String, Codable, Hashable, Sendable, CaseIterable {
        case agent, person, osmates
    }

    public enum Action: String, Codable, Hashable, Sendable, CaseIterable {
        case look, click, type, useControl, run, readFile, writeFile, copyFile, useClipboard, takeSnapshot, revert
        case power, changeSettings, changeNetwork, startSession, endSession, takeControl, returnControl, ask, answer
        case create, clone, delete, move, signIn
    }

    public enum Outcome: String, Codable, Hashable, Sendable, CaseIterable {
        case done, failed, refused, asked
    }

    public var id: UInt64
    public var time: Date
    public var sessionID: String?
    public var actor: Actor
    public var actorName: String
    public var action: Action
    public var title: String
    public var outcome: Outcome

    public init(
        id: UInt64, time: Date, sessionID: String?, actor: Actor, actorName: String, action: Action, title: String,
        outcome: Outcome
    ) {
        self.id = id
        self.time = time
        self.sessionID = sessionID
        self.actor = actor
        self.actorName = actorName
        self.action = action
        self.title = title
        self.outcome = outcome
    }
}

public enum ServedSavedFirst: String, Codable, Hashable, Sendable, CaseIterable {
    case nothing, disk, diskAndMemory
}

public struct ServedUndo: Codable, Hashable, Sendable {
    public var snapshot: UUID
    public var agent: String
    public var sessionID: String?
    public var returnsTo: Date
    public var savesFirst: ServedSavedFirst
    public var turnsOff: Bool

    public init(
        snapshot: UUID, agent: String, sessionID: String?, returnsTo: Date, savesFirst: ServedSavedFirst,
        turnsOff: Bool
    ) {
        self.snapshot = snapshot
        self.agent = agent
        self.sessionID = sessionID
        self.returnsTo = returnsTo
        self.savesFirst = savesFirst
        self.turnsOff = turnsOff
    }
}

public struct ServedSnapshot: Codable, Hashable, Sendable {
    public enum Contents: String, Codable, Hashable, Sendable, CaseIterable {
        case disk, diskAndMemory, diskAfterPowerCut
    }

    public enum Origin: String, Codable, Hashable, Sendable, CaseIterable {
        case person, agent, agentSession, guest, schedule, beforeRevert, beforeUpdate, beforeDrivers
        case beforeSystemUpdate, move

        public init(_ origin: SnapshotOrigin) {
            self =
                switch origin.kind {
                case .manual: .person
                case .agent: .agent
                case .agentSession, .codeSession: .agentSession
                case .guest: .guest
                case .schedule: .schedule
                case .beforeRevert, .beforeGuestRevert: .beforeRevert
                case .beforeUpdate, .beforeFirmwareUpdate: .beforeUpdate
                case .beforeDrivers: .beforeDrivers
                case .beforeMacOSUpdate: .beforeSystemUpdate
                case .checkpoint, .received: .move
                }
        }
    }

    public var id: UUID
    // What a person, an agent or a guest's program called it.
    public var name: String?
    public var title: String
    public var createdAt: Date
    public var contents: Contents
    public var origin: Origin
    public var isKept: Bool
    public var hasPicture: Bool
    public var reclaimable: UInt64?

    public init(_ details: SnapshotDetails) {
        let record = details.record
        id = record.id
        name = record.origin.automaticName == nil ? record.name : nil
        title = record.name
        createdAt = record.createdAt
        contents = record.includesMemory ? .diskAndMemory : record.isCrashConsistent ? .diskAfterPowerCut : .disk
        origin = Origin(record.origin)
        isKept = record.isKept
        hasPicture = details.hasScreen
        reclaimable = details.reclaimableBytes
    }
}

public struct ServedSnapshots: Codable, Hashable, Sendable {
    // Newest first.
    public var items: [ServedSnapshot]
    public var savesFirst: ServedSavedFirst
    public var turnsOff: Bool
    public var savesFirstProblem: ServedProblem?

    public init(
        items: [ServedSnapshot], savesFirst: ServedSavedFirst, turnsOff: Bool, savesFirstProblem: ServedProblem? = nil
    ) {
        self.items = items
        self.savesFirst = savesFirst
        self.turnsOff = turnsOff
        self.savesFirstProblem = savesFirstProblem
    }
}
