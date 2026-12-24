import Foundation

// Work on the Mac that takes a while. It goes on without this app.
public struct MacJob: Hashable, Sendable, Identifiable {
    public enum Kind: Hashable, Sendable {
        case start, startFromDisk, suspend, shutDown, restart, forceStop
        case create, clone, delete, snapshot, revert, deleteSnapshot, undo, growDisk
        case other(String)
    }

    public enum State: Hashable, Sendable {
        case running, succeeded, cancelled
        case failed(MacProblem?)
        case other(String)
    }

    public var id: String
    public var kind: Kind
    // The Mac's words, for a kind this version doesn't know.
    public var title: String
    public var state: State
    public var machineID: String?
    public var creationID: String?
    public var progress: JobProgress
    public var canCancel: Bool
    public var createdAt: Date
    public var updatedAt: Date

    public init(
        id: String, kind: Kind, title: String = "", state: State = .running, machineID: String? = nil,
        creationID: String? = nil, progress: JobProgress = .init(), canCancel: Bool = false,
        createdAt: Date = .distantPast, updatedAt: Date = .distantPast
    ) {
        self.id = id
        self.kind = kind
        self.title = title
        self.state = state
        self.machineID = machineID
        self.creationID = creationID
        self.progress = progress
        self.canCancel = canCancel
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    public var isRunning: Bool { state == .running }

    public var problem: MacProblem? { if case .failed(let problem) = state { problem } else { nil } }

    public var hasFailed: Bool { if case .failed = state { true } else { false } }
}

public struct JobProgress: Hashable, Sendable {
    public struct Step: Hashable, Sendable {
        public enum Kind: Hashable, Sendable {
            case preparing, waiting, downloading, verifying, expanding, copying, installing, installingDesktop
            case installingGuestAgent, startingSystem, shuttingDown, saving, sending, receiving, finishing, stopping
            case other(String)
        }

        public var kind: Kind
        public var title: String?
        public var doneBytes: Int64?
        public var totalBytes: Int64?
        // The machines that have to stop first.
        public var waitsFor: [String]

        public init(
            _ kind: Kind, title: String? = nil, doneBytes: Int64? = nil, totalBytes: Int64? = nil,
            waitsFor: [String] = []
        ) {
            self.kind = kind
            self.title = title
            self.doneBytes = doneBytes
            self.totalBytes = totalBytes
            self.waitsFor = waitsFor
        }
    }

    // Of all of it, from 0 to 1. Nil while the Mac can't say.
    public var fraction: Double?
    public var step: Step?

    public init(fraction: Double? = nil, step: Step? = nil) {
        self.fraction = fraction
        self.step = step
    }
}

// A machine that isn't there yet.
public struct Creation: Hashable, Sendable, Identifiable {
    public enum State: Hashable, Sendable {
        case running, stopped, done
        case other(String)
    }

    public var id: String
    public var name: String
    public var systemTitle: String?
    public var state: State
    public var progress: JobProgress
    // Why it stopped.
    public var problem: MacProblem?
    public var machineID: String?

    public init(
        id: String, name: String, systemTitle: String? = nil, state: State = .running,
        progress: JobProgress = .init(), problem: MacProblem? = nil, machineID: String? = nil
    ) {
        self.id = id
        self.name = name
        self.systemTitle = systemTitle
        self.state = state
        self.progress = progress
        self.problem = problem
        self.machineID = machineID
    }
}
