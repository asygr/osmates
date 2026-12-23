import Foundation

// Where long work stands, for a job and for a creation.
public struct ServedProgress: Codable, Hashable, Sendable {
    public enum Kind: String, Codable, Hashable, Sendable, CaseIterable {
        case preparing, waiting, downloading, verifying, expanding, copying, installing, installingDesktop
        case installingGuestAgent, startingSystem, shuttingDown, saving, sending, receiving, finishing, stopping
    }

    public var kind: Kind
    public var title: String?
    public var fraction: Double?
    public var done: UInt64?
    public var total: UInt64?
    // The machines that have to stop first.
    public var waitsFor: [String]

    public init(
        _ kind: Kind, title: String? = nil, fraction: Double? = nil, done: UInt64? = nil, total: UInt64? = nil,
        waitsFor: [String] = []
    ) {
        self.kind = kind
        self.title = title
        self.fraction = fraction
        self.done = done
        self.total = total
        self.waitsFor = waitsFor
    }

    public init(_ step: CreationStep, title: String? = nil) {
        let kind: Kind =
            switch step {
            case .preparing, .readingMachine: .preparing
            case .waitingForMacOS: .waiting
            case .downloading, .downloadingSimulator: .downloading
            case .verifying: .verifying
            case .unpacking: .expanding
            case .copyingInstallationFile, .copyingXcode, .convertingDisk: .copying
            case .installingMacOS, .installingWindows, .installingLinux, .settingUpTemplate, .settingUpXcode:
                .installing
            case .installingDesktop: .installingDesktop
            case .installingGuestAgent: .installingGuestAgent
            case .startingMacOS: .startingSystem
            case .finishing: .finishing
            case .stopping: .stopping
            }
        self.init(kind, title: title ?? step.description, fraction: step.fraction)
        switch step {
        case .downloading(let received, let total): (done, self.total) = (received, total)
        case .copyingInstallationFile(let copied, let total), .convertingDisk(let copied, let total):
            (done, self.total) = (copied, total)
        default: break
        }
    }
}

public struct ServedJob: Codable, Hashable, Sendable {
    public enum Kind: String, Codable, Hashable, Sendable, CaseIterable {
        case start, startFromDisk, suspend, shutDown, restart, forceStop, create, clone, delete, snapshot, revert
        case deleteSnapshot, undo, growDisk, compactDisk, signIn, move, receive, update
    }

    public var id: JobID
    public var kind: Kind
    public var title: String
    public var state: JobState
    public var machine: VirtualMachineID?
    // A creation has its machine's ID.
    public var creation: VirtualMachineID?
    public var progress: ServedProgress?
    public var canCancel: Bool
    public var problem: ServedProblem?
    // The machine made, the snapshot taken, and what was saved before a revert or an undo.
    public var madeMachine: VirtualMachineID?
    public var snapshot: UUID?
    public var savedSnapshot: UUID?
    public var createdAt: Date
    public var updatedAt: Date

    public init(
        id: JobID, kind: Kind, title: String, state: JobState, machine: VirtualMachineID? = nil,
        creation: VirtualMachineID? = nil, progress: ServedProgress? = nil, canCancel: Bool = false,
        problem: ServedProblem? = nil, madeMachine: VirtualMachineID? = nil, snapshot: UUID? = nil,
        savedSnapshot: UUID? = nil, createdAt: Date, updatedAt: Date
    ) {
        self.id = id
        self.kind = kind
        self.title = title
        self.state = state
        self.machine = machine
        self.creation = creation
        self.progress = progress
        self.canCancel = canCancel
        self.problem = problem
        self.madeMachine = madeMachine
        self.snapshot = snapshot
        self.savedSnapshot = savedSnapshot
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }
}

public struct ServedCreation: Codable, Hashable, Sendable {
    public enum State: String, Codable, Hashable, Sendable, CaseIterable {
        case running, stopped, done
    }

    public var id: VirtualMachineID
    public var name: String
    public var systemTitle: String?
    public var state: State
    public var job: JobID?
    public var progress: ServedProgress?
    public var problem: ServedProblem?
    public var createdAt: Date

    public init(
        id: VirtualMachineID, name: String, systemTitle: String?, state: State, job: JobID? = nil,
        progress: ServedProgress? = nil, problem: ServedProblem? = nil, createdAt: Date
    ) {
        self.id = id
        self.name = name
        self.systemTitle = systemTitle
        self.state = state
        self.job = job
        self.progress = progress
        self.problem = problem
        self.createdAt = createdAt
    }
}

public struct ServedRange: Codable, Hashable, Sendable {
    public var minimum: UInt64
    public var maximum: UInt64
    public var step: UInt64
    public var usual: UInt64

    public init(minimum: UInt64, maximum: UInt64, step: UInt64, usual: UInt64) {
        self.minimum = minimum
        self.maximum = max(minimum, maximum)
        self.step = step
        self.usual = min(max(usual, minimum), self.maximum)
    }

    public func holds(_ value: UInt64) -> Bool {
        (minimum...maximum).contains(value) && value.isMultiple(of: step)
    }
}

// What a new machine can be made from: a system of the catalog, or a template of this Mac, which is cloned.
public struct ServedSystem: Codable, Hashable, Sendable {
    public enum Kind: String, Codable, Hashable, Sendable, CaseIterable {
        case system, desktop, template
    }

    public enum Password: String, Codable, Hashable, Sendable, CaseIterable {
        case notAsked, optional, required
    }

    public var id: String
    public var title: String
    public var system: ServedSummary.System
    public var kind: Kind
    public var machine: VirtualMachineID?
    // Why it can't be made from here.
    public var problem: ServedProblem?
    public var password: Password
    public var takesUserName: Bool
    public var cpuCount: ServedRange?
    public var memorySize: ServedRange?
    public var diskSize: ServedRange?

    public init(
        id: String, title: String, system: ServedSummary.System, kind: Kind, machine: VirtualMachineID? = nil,
        problem: ServedProblem? = nil, password: Password = .notAsked, takesUserName: Bool = false,
        cpuCount: ServedRange? = nil, memorySize: ServedRange? = nil, diskSize: ServedRange? = nil
    ) {
        self.id = id
        self.title = title
        self.system = system
        self.kind = kind
        self.machine = machine
        self.problem = problem
        self.password = password
        self.takesUserName = takesUserName
        self.cpuCount = cpuCount
        self.memorySize = memorySize
        self.diskSize = diskSize
    }
}

public struct ServedEstimate: Codable, Hashable, Sendable {
    public var needed: UInt64
    public var available: UInt64
    public var download: UInt64

    public init(needed: UInt64, available: UInt64, download: UInt64) {
        self.needed = needed
        self.available = available
        self.download = download
    }
}

public struct ServedMoveTarget: Codable, Hashable, Sendable {
    public var mac: String
    public var name: String
    public var problem: ServedProblem?
    public var bytes: UInt64?

    public init(mac: String, name: String, problem: ServedProblem? = nil, bytes: UInt64? = nil) {
        self.mac = mac
        self.name = name
        self.problem = problem
        self.bytes = bytes
    }
}
