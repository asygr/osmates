import Foundation

// A machine as a device reads it: what the document's operations about machines need, and no path of this Mac. Every
// raw value is the document's own word (docs/remote-protocol.md).
public struct ServedSummary: Codable, Hashable, Sendable {
    public enum State: String, Codable, Hashable, Sendable, CaseIterable {
        case starting, waitingToStart, running, paused, stopping, off, failed, suspended, offline
    }

    public enum System: String, Codable, Hashable, Sendable, CaseIterable {
        case linux, macOS, windows, freeBSD

        // Nil for Android, which the API has no word for.
        public init?(_ system: GuestOperatingSystem) {
            switch system {
            case .linux: self = .linux
            case .macOS: self = .macOS
            case .windows: self = .windows
            case .freeBSD: self = .freeBSD
            case .android: return nil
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

    // What says more than the state's own word.
    public struct StateDetail: Codable, Hashable, Sendable {
        public enum Kind: String, Codable, Hashable, Sendable, CaseIterable {
            case installingUpdates, waitingForMachines
        }

        public var kind: Kind
        public var title: String
        public var percent: Int?
        public var waitsFor: [String]

        public init(_ kind: Kind, title: String, percent: Int? = nil, waitsFor: [String] = []) {
            self.kind = kind
            self.title = title
            self.percent = percent
            self.waitsFor = waitsFor
        }
    }

    public struct Place: Codable, Hashable, Sendable {
        public enum Kind: String, Codable, Hashable, Sendable, CaseIterable {
            case thisMac, otherMac, moved, parked, leaving, arriving, preparing, missing
        }

        public var kind: Kind
        public var title: String
        public var macName: String?
        public var storeName: String?
        public var since: Date?

        public init(
            _ kind: Kind, title: String, macName: String? = nil, storeName: String? = nil, since: Date? = nil
        ) {
            self.kind = kind
            self.title = title
            self.macName = macName
            self.storeName = storeName
            self.since = since
        }
    }

    public var id: VirtualMachineID
    public var name: String
    public var state: State
    public var stateDetail: StateDetail?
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
        id: VirtualMachineID, name: String, state: State, stateDetail: StateDetail? = nil,
        stateProblem: ServedProblem? = nil,
        system: System? = nil, systemTitle: String? = nil, cpuCount: Int? = nil, memorySize: UInt64? = nil,
        diskSize: UInt64? = nil, isTemplate: Bool = false, isTemporary: Bool = false, agent: Agent? = nil,
        jobs: [JobID] = [], place: Place? = nil, actions: [ServedAction] = []
    ) {
        self.id = id
        self.name = name
        self.state = state
        self.stateDetail = stateDetail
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

    // What happened, which a client words itself.
    public enum Event: String, Codable, Hashable, Sendable, CaseIterable {
        case readAboutMachine, lookedAtScreen, searchedScreen, readControls, openedScreen, usedControl, usedInput,
            typedText
        case ranProgram, ranProgramInCopy, openedTerminal, readFile, receivedFile, wroteFile, sentFile
        case copiedFromMac, copiedToMac, copiedFiles, copiedWorkspace, tookWorkspaceChanges, exportedDisk
        case sentToRegistry, readClipboard, wroteClipboard, copiedThroughClipboard, tookSnapshot, reverted
        case undidSession, deletedSnapshot, changedSnapshot, renamedSnapshot, keptSnapshot, releasedSnapshot
        case started, startedFromDisk, suspended, resumed, paused, restarted, stopped, shutDown, forcedToStop
        case renamed, changedSettings, grewDisk, compactedDisk, resizedDisplay, showedAppsOnly, attachedUSB
        case detachedUSB, updatedMacOS, updatedFirmware, acceptedHostKeys, changedForwards, changedNetwork
        case changedNetworkAccess, isolated, startedSession, releasedSession, endedSession, tookControl
        case returnedControl, answeredQuestion, created, continuedCreation, madeAsCopy, cloned, deleted
        case signedIn, movedToVolume, movedThroughStore, movedToMac, takenBack

        public var action: Action {
            switch self {
            case .readAboutMachine, .lookedAtScreen, .searchedScreen, .readControls, .openedScreen: .look
            case .usedControl: .useControl
            case .usedInput: .click
            case .typedText: .type
            case .ranProgram, .ranProgramInCopy, .openedTerminal: .run
            case .readFile, .receivedFile: .readFile
            case .wroteFile, .sentFile: .writeFile
            case .copiedFromMac, .copiedToMac, .copiedFiles, .copiedWorkspace, .tookWorkspaceChanges,
                .exportedDisk, .sentToRegistry:
                .copyFile
            case .readClipboard, .wroteClipboard, .copiedThroughClipboard: .useClipboard
            case .tookSnapshot: .takeSnapshot
            case .reverted, .undidSession: .revert
            case .deletedSnapshot, .changedSnapshot, .renamedSnapshot, .keptSnapshot, .releasedSnapshot,
                .renamed, .changedSettings, .grewDisk, .compactedDisk, .resizedDisplay, .showedAppsOnly,
                .attachedUSB, .detachedUSB, .updatedMacOS, .updatedFirmware, .acceptedHostKeys:
                .changeSettings
            case .started, .startedFromDisk, .suspended, .resumed, .paused, .restarted, .stopped, .shutDown,
                .forcedToStop:
                .power
            case .changedForwards, .changedNetwork, .changedNetworkAccess, .isolated: .changeNetwork
            case .startedSession: .startSession
            case .releasedSession, .endedSession: .endSession
            case .tookControl: .takeControl
            case .returnedControl: .returnControl
            case .answeredQuestion: .answer
            case .created, .continuedCreation: .create
            case .madeAsCopy, .cloned: .clone
            case .deleted: .delete
            case .signedIn: .signIn
            case .movedToVolume, .movedThroughStore, .movedToMac, .takenBack: .move
            }
        }

        // For a client that doesn't know the event.
        public var title: String {
            switch self {
            case .readAboutMachine: "Read about the machine"
            case .lookedAtScreen: "Look at the screen"
            case .searchedScreen: "Look for text on the screen"
            case .readControls: "Read the screen’s controls"
            case .openedScreen: "Open the screen"
            case .usedControl: "Use a control"
            case .usedInput: "Use the keyboard and pointer"
            case .typedText: "Type text"
            case .ranProgram: "Run a program"
            case .ranProgramInCopy: "Run a program in a copy"
            case .openedTerminal: "Open a terminal"
            case .readFile: "Read a file"
            case .receivedFile: "Get a file from it"
            case .wroteFile: "Write a file"
            case .sentFile: "Send it a file"
            case .copiedFromMac: "Copy files from the Mac"
            case .copiedToMac: "Copy files to the Mac"
            case .copiedFiles: "Copy files"
            case .copiedWorkspace: "Copy a workspace in"
            case .tookWorkspaceChanges: "Take the workspace’s changes"
            case .exportedDisk: "Export a disk"
            case .sentToRegistry: "Send it to a registry"
            case .readClipboard: "Read the clipboard"
            case .wroteClipboard: "Write the clipboard"
            case .copiedThroughClipboard: "Copy files through the clipboard"
            case .tookSnapshot: "Take a snapshot"
            case .reverted: "Revert to a snapshot"
            case .undidSession: "Undo the agent’s session"
            case .deletedSnapshot: "Delete a snapshot"
            case .changedSnapshot: "Change a snapshot"
            case .renamedSnapshot: "Rename a snapshot"
            case .keptSnapshot: "Keep a snapshot"
            case .releasedSnapshot: "Let a snapshot go"
            case .started: "Start it"
            case .startedFromDisk: "Start it from its disk"
            case .suspended: "Suspend it"
            case .resumed: "Resume it"
            case .paused: "Pause it"
            case .restarted: "Restart it"
            case .stopped: "Stop it"
            case .shutDown: "Shut it down"
            case .forcedToStop: "Force it to stop"
            case .renamed: "Rename it"
            case .changedSettings: "Change settings"
            case .grewDisk: "Make the disk larger"
            case .compactedDisk: "Compact the disk"
            case .resizedDisplay: "Change the display’s size"
            case .showedAppsOnly: "Show the apps without the desktop"
            case .attachedUSB: "Attach a USB device"
            case .detachedUSB: "Detach a USB device"
            case .updatedMacOS: "Update macOS"
            case .updatedFirmware: "Update its firmware"
            case .acceptedHostKeys: "Accept its new SSH keys"
            case .changedForwards: "Change port forwards"
            case .changedNetwork: "Change the network"
            case .changedNetworkAccess: "Change network access"
            case .isolated: "Isolate it"
            case .startedSession: "Start using the machine"
            case .releasedSession: "Stop using the machine"
            case .endedSession: "End the agent’s session"
            case .tookControl: "Take control"
            case .returnedControl: "Give control back"
            case .answeredQuestion: "Answer a question"
            case .created: "Create it"
            case .continuedCreation: "Go on creating it"
            case .madeAsCopy: "Make it as a copy"
            case .cloned: "Clone it"
            case .deleted: "Delete it"
            case .signedIn: "Sign in"
            case .movedToVolume: "Move it to another volume"
            case .movedThroughStore: "Move it through its store"
            case .movedToMac: "Move it to another Mac"
            case .takenBack: "Take it back"
            }
        }
    }

    public enum Outcome: String, Codable, Hashable, Sendable, CaseIterable {
        case done, failed, refused, asked
    }

    public var id: UInt64
    public var time: Date
    public var sessionID: String?
    public var actor: Actor
    public var actorName: String
    public var event: Event
    public var outcome: Outcome

    public init(
        id: UInt64, time: Date, sessionID: String?, actor: Actor, actorName: String, event: Event,
        outcome: Outcome
    ) {
        self.id = id
        self.time = time
        self.sessionID = sessionID
        self.actor = actor
        self.actorName = actorName
        self.event = event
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

    // What a snapshot was taken for, where nobody named it.
    public struct Occasion: Codable, Hashable, Sendable {
        public enum Kind: String, Codable, Hashable, Sendable, CaseIterable {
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

        public init?(_ origin: SnapshotOrigin) {
            switch origin {
            case .manual, .agent: return nil
            case .agentSession(let mark): self.init(.beforeAgentSession, mark.clientName)
            case .codeSession(let agent, _): self.init(.beforeAgentSession, agent.title)
            case .beforeRevert(_, let client?): self.init(.beforeUndoingSession, client)
            case .beforeRevert(let target, nil): self.init(.beforeReverting, target)
            case .beforeGuestRevert(let target): self.init(.beforeProgramReverted, target)
            case .schedule(.hourly): self.init(.hourly)
            case .schedule(.daily): self.init(.daily)
            case .schedule(.never): self.init(.scheduled)
            case .beforeUpdate(_, let to): self.init(.beforeOSMatesUpdate, to.version)
            case .beforeMacOSUpdate(let mark): self.init(.beforeMacOSUpdate, (mark.to ?? mark.upgrade)?.description)
            case .beforeDrivers(let set, _): self.init(.beforeWindowsDrivers, set)
            case .beforeFirmwareUpdate(_, let to): self.init(.beforeFirmwareUpdate, to)
            case .guest(let account): self.init(.askedByAccount, account)
            case .checkpoint(let sequence): self.init(.checkpoint, String(sequence))
            case .received(let sequence): self.init(.receivedCheckpoint, String(sequence))
            }
        }
    }

    public var id: UUID
    // What a person, an agent or a guest's program called it.
    public var name: String?
    public var occasion: Occasion?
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
        occasion = record.origin.gave(record.name) ? Occasion(record.origin) : nil
        name = occasion == nil ? record.name : nil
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
