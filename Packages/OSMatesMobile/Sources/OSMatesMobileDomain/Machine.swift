import Foundation

public struct MachineReference: Hashable, Sendable, Codable, Identifiable {
    public var macID: String
    public var machineID: String

    public init(macID: String, machineID: String) {
        self.macID = macID
        self.machineID = machineID
    }

    public var id: Self { self }
}

public enum MachineState: Hashable, Sendable, Codable {
    case starting, waitingToStart, running, paused, stopping, off, failed, suspended, offline
    // A state of a newer Mac, in its own word.
    case other(String)

    // The Mac opens a view of it. One that is stopping has a last picture alone.
    public var hasScreen: Bool { self == .running || self == .paused }

    // It has a screen to show a picture of.
    public var isOn: Bool {
        switch self {
        case .running, .paused, .stopping: true
        case .starting, .waitingToStart, .off, .failed, .suspended, .offline, .other: false
        }
    }
}

public enum GuestSystem: Hashable, Sendable {
    case linux, macOS, windows, freeBSD, android, other
}

public struct AgentHold: Hashable, Sendable {
    public var name: String
    // A person took control.
    public var isPaused: Bool

    public init(name: String, isPaused: Bool) {
        self.name = name
        self.isPaused = isPaused
    }
}

// What says more than the state's own word.
public enum StateDetail: Hashable, Sendable {
    case installingUpdates(percent: Int?)
    case waitingForMachines([String])
    // The Mac's words.
    case other(String)
}

// Where a machine that moves between Macs is.
public enum MachineWhereabouts: Hashable, Sendable {
    case thisMac, parked, leaving, arriving, preparing
    case otherMac(String?)
    case moved(to: String?)
    case missing(store: String?)
    // The Mac's words.
    case other(String)
}

public struct MachineSummary: Hashable, Sendable, Identifiable {
    public var id: String
    public var name: String
    public var state: MachineState
    public var stateDetail: StateDetail?
    public var problem: MacProblem?
    public var system: GuestSystem
    public var systemTitle: String?
    public var cpuCount: Int?
    public var memoryBytes: Int64?
    public var diskBytes: Int64?
    public var isTemplate: Bool
    // It goes away when it stops.
    public var isTemporary: Bool
    public var agent: AgentHold?
    public var place: MachineWhereabouts?
    public var actions: [MachineAction]

    public init(
        id: String, name: String, state: MachineState, stateDetail: StateDetail? = nil, problem: MacProblem? = nil,
        system: GuestSystem = .other, systemTitle: String? = nil, cpuCount: Int? = nil, memoryBytes: Int64? = nil,
        diskBytes: Int64? = nil, isTemplate: Bool = false, isTemporary: Bool = false, agent: AgentHold? = nil,
        place: MachineWhereabouts? = nil, actions: [MachineAction] = []
    ) {
        self.id = id
        self.name = name
        self.state = state
        self.stateDetail = stateDetail
        self.problem = problem
        self.system = system
        self.systemTitle = systemTitle
        self.cpuCount = cpuCount
        self.memoryBytes = memoryBytes
        self.diskBytes = diskBytes
        self.isTemplate = isTemplate
        self.isTemporary = isTemporary
        self.agent = agent
        self.place = place
        self.actions = actions
    }
}

// What a forced stop would do now.
public enum ForceStopWarning: Hashable, Sendable { case losesUnsavedWork, breaksShutdown, breaksUpdate }

public struct MachineDetails: Hashable, Sendable {
    public struct Display: Hashable, Sendable {
        public var width: Int
        public var height: Int

        public init(width: Int, height: Int) {
            self.width = width
            self.height = height
        }
    }

    // Keys the Mac offers to send, in its words. Pressed in this order.
    public struct KeyCombination: Hashable, Sendable {
        public var title: String
        // On the HID Keyboard/Keypad page.
        public var usages: [UInt16]

        public init(title: String, usages: [UInt16]) {
            self.title = title
            self.usages = usages
        }
    }

    public struct SharedFolder: Hashable, Sendable {
        public var name: String
        public var isReadOnly: Bool

        public init(name: String, isReadOnly: Bool) {
            self.name = name
            self.isReadOnly = isReadOnly
        }
    }

    public enum GuestAgent: Hashable, Sendable {
        case missing, starting, running, outdated
        case other(String)
    }

    public var summary: MachineSummary
    public var displays: [Display]
    public var keyCombinations: [KeyCombination]
    public var guestAgent: GuestAgent
    // The account signed in, and what the guest says it runs.
    public var userName: String?
    public var guestVersion: String?
    public var sharedFolders: [SharedFolder]
    public var usbDevices: [String]
    public var hasCamera: Bool?
    public var hasMicrophone: Bool?
    public var hasSecureBoot: Bool?
    public var hasTPM: Bool?
    public var hasNestedVirtualization: Bool?
    public var snapshotCount: Int?
    public var forceStopWarning: ForceStopWarning?

    public init(
        summary: MachineSummary, displays: [Display] = [], keyCombinations: [KeyCombination] = [],
        guestAgent: GuestAgent = .missing, userName: String? = nil, guestVersion: String? = nil,
        sharedFolders: [SharedFolder] = [], usbDevices: [String] = [],
        hasCamera: Bool? = nil, hasMicrophone: Bool? = nil, hasSecureBoot: Bool? = nil, hasTPM: Bool? = nil,
        hasNestedVirtualization: Bool? = nil, snapshotCount: Int? = nil, forceStopWarning: ForceStopWarning? = nil
    ) {
        self.summary = summary
        self.displays = displays
        self.keyCombinations = keyCombinations
        self.guestAgent = guestAgent
        self.userName = userName
        self.guestVersion = guestVersion
        self.sharedFolders = sharedFolders
        self.usbDevices = usbDevices
        self.hasCamera = hasCamera
        self.hasMicrophone = hasMicrophone
        self.hasSecureBoot = hasSecureBoot
        self.hasTPM = hasTPM
        self.hasNestedVirtualization = hasNestedVirtualization
        self.snapshotCount = snapshotCount
        self.forceStopWarning = forceStopWarning
    }
}

public struct MachineUsage: Hashable, Sendable {
    public var diskBytes: Int64
    public var usedBytes: Int64
    public var snapshotBytes: Int64?

    public init(diskBytes: Int64, usedBytes: Int64, snapshotBytes: Int64? = nil) {
        self.diskBytes = diskBytes
        self.usedBytes = usedBytes
        self.snapshotBytes = snapshotBytes
    }
}

public struct MachinePicture: Hashable, Sendable {
    public var png: Data
    public var tag: String?

    public init(png: Data, tag: String?) {
        self.png = png
        self.tag = tag
    }
}
