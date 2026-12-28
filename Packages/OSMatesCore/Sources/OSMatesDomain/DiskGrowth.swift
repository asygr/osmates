import Foundation

// A disk only grows, while its machine is stopped; the guest fills it at its next start (ADR-0088).
public enum DiskGrowth {
    public static let unit: UInt64 = 1 << 20
    // What may follow the system partition unused once it grew: the backup GPT, 1 MiB alignment and APFS's rounding.
    public static let spaceLeftLimit: UInt64 = 16 << 20
    public static let failureLimit = 3

    public enum Kind: Hashable, Sendable {
        case grow
        // The same size: the guest is asked again to fill the disk.
        case askGuestAgain
    }

    public static func validate(current: UInt64, requested: UInt64) throws(DiskGrowthError) -> Kind {
        if requested == current { return .askGuestAgain }
        guard requested > current else { throw .smaller(current: current) }
        guard requested % unit == 0 else { throw .notWholeMiB }
        guard requested <= MachineConfiguration.maximumDiskSize else {
            throw .tooLarge(maximum: MachineConfiguration.maximumDiskSize)
        }
        return .grow
    }

    // Binary units for every size the domain's texts give, disks and memory alike.
    public static func spoken(_ bytes: UInt64) -> String {
        Wording.english.binarySize(bytes)
    }
}

public enum DiskGrowthError: Error, Codable, Hashable, Sendable {
    case smaller(current: UInt64)
    case notWholeMiB
    case tooLarge(maximum: UInt64)
    case notOnAndroid

    public func description(of machine: String, in words: Wording = .english) -> String {
        switch self {
        case .smaller(let current):
            words(
                """
                A disk only grows: \(machine)'s is \(words.binarySize(current)). Revert to a snapshot from before \
                to get a smaller one.
                """)
        case .notWholeMiB:
            words("A disk grows in whole MiB.")
        case .tooLarge(let maximum):
            words("A disk grows to \(words.binarySize(maximum)) at most.")
        case .notOnAndroid:
            words("Android does not grow its data into a larger disk. Create a machine with the size you need.")
        }
    }
}

public struct DiskGrowthPlan: Hashable, Sendable {
    public var current: UInt64
    public var size: UInt64
    // macOS keeps its recovery container at the disk's end, which the host moves.
    public var macOS: MacOSDiskGrowth?
    // What the host writes besides the hole the growth leaves.
    public var hostWrites: UInt64

    public init(current: UInt64, size: UInt64, macOS: MacOSDiskGrowth? = nil, hostWrites: UInt64 = 0) {
        self.current = current
        self.size = size
        self.macOS = macOS
        self.hostWrites = hostWrites
    }
}

public struct DiskGrowthResult: Codable, Hashable, Sendable {
    public var before: UInt64
    public var after: UInt64
    // The bytes of macOS' recovery container written at the disk's new end.
    public var movedRecovery: UInt64?
    public var askedGuestAgain: Bool
    public var elapsed: Milliseconds

    public init(
        before: UInt64, after: UInt64, movedRecovery: UInt64? = nil, askedGuestAgain: Bool, elapsed: Milliseconds
    ) {
        self.before = before
        self.after = after
        self.movedRecovery = movedRecovery
        self.askedGuestAgain = askedGuestAgain
        self.elapsed = elapsed
    }
}

// A growth the guest has yet to make, which config.json and snapshots keep.
public struct PartitionGrowth: Codable, Hashable, Sendable {
    public var diskSize: UInt64
    // The guest's words, or the check's, from the last try.
    @StatedReason public var problem: FailureReason?
    // False once the guest cannot grow it, or a tool failed three times: asking for the size again starts over.
    public var retries: Bool
    public var failures: Int

    public init(diskSize: UInt64, problem: FailureReason? = nil, retries: Bool = true, failures: Int = 0) {
        self.diskSize = diskSize
        self.problem = problem
        self.retries = retries
        self.failures = failures
    }

    public static func pending(_ diskSize: UInt64) -> PartitionGrowth {
        PartitionGrowth(diskSize: diskSize)
    }

    // Nil once the guest's volume fills the disk.
    public func recording(_ outcome: PartitionGrowthOutcome) -> PartitionGrowth? {
        var next = self
        switch outcome {
        case .grown:
            return nil
        case .waiting(let reason):
            next.problem = reason
        case .toolFailed(let reason):
            next.problem = reason
            next.failures += 1
            next.retries = next.failures < DiskGrowth.failureLimit
        case .failed(let reason):
            next.problem = reason
            next.retries = false
        }
        return next
    }

    // On absolute values, so that it holds whoever grew the volume and in however many calls.
    public static func judge(_ report: GuestDiskGrowth, expected: UInt64) -> PartitionGrowthOutcome {
        switch report.result {
        case .notYet: return .waiting(report.reason.map { FailureReason($0) } ?? .partitionGrowth(.notReady))
        case .cannotGrow: return .failed(report.reason.map { FailureReason($0) } ?? .partitionGrowth(.cannotGrow))
        case .toolFailed: return .toolFailed(report.reason.map { FailureReason($0) } ?? .partitionGrowth(.toolFailed))
        case .grown, .alreadyFills: break
        }
        if report.diskSize != expected {
            return .waiting(.partitionGrowth(.guestSees(diskSize: report.diskSize, expected: expected)))
        }
        if report.spaceAfter > DiskGrowth.spaceLeftLimit {
            return .waiting(.partitionGrowth(.spaceAfterPartition(report.spaceAfter)))
        }
        if report.volumeSize < report.partitionSize - report.partitionSize / 10 {
            return .waiting(
                .partitionGrowth(.volume(size: report.volumeSize, partitionSize: report.partitionSize)))
        }
        return .grown(volume: report.volume, size: report.volumeSize, free: report.volumeFree)
    }
}

public enum PartitionGrowthOutcome: Hashable, Sendable {
    case grown(volume: String, size: UInt64, free: UInt64)
    // The guest is not ready, or its answer does not fill the disk yet; the next start asks again.
    case waiting(FailureReason)
    case toolFailed(FailureReason)
    // The guest cannot grow it: its layout, file system or tools.
    case failed(FailureReason)

    // What the worker records; osmatesd says whether a later start tries again, which it alone knows.
    public func event(retrying: Bool) -> VirtualMachineEvent.Kind {
        switch self {
        case .grown(let volume, let size, let free): .partitionGrown(volume: volume, size: size, free: free)
        case .waiting(let reason): .partitionGrowthWaits(reason: reason)
        case .toolFailed(let reason), .failed(let reason): .partitionGrowthFailed(reason: reason, retries: retrying)
        }
    }

    // A failure the worker says a later start tries again is a tool's.
    public init?(_ event: VirtualMachineEvent.Kind) {
        switch event {
        case .partitionGrown(let volume, let size, let free): self = .grown(volume: volume, size: size, free: free)
        case .partitionGrowthWaits(let reason): self = .waiting(reason)
        case .partitionGrowthFailed(let reason, true): self = .toolFailed(reason)
        case .partitionGrowthFailed(let reason, false): self = .failed(reason)
        default: return nil
        }
    }
}

// Every size is the guest's word, used only for the check and the text.
public struct GuestDiskGrowth: Codable, Hashable, Sendable {
    public enum Result: String, Codable, Hashable, Sendable {
        case grown
        case alreadyFills = "already-fills"
        case notYet = "not-yet"
        case cannotGrow = "cannot-grow"
        case toolFailed = "tool-failed"
    }

    // Windows' recovery partition, made again at the disk's end (ADR-0088 point 6).
    public struct Recovery: Codable, Hashable, Sendable {
        public var size: UInt64
        public var enabled: Bool

        public init(size: UInt64, enabled: Bool) {
            self.size = size
            self.enabled = enabled
        }
    }

    public var result: Result
    public var reason: String?
    public var diskSize: UInt64
    // `/`, `C:` or the boot volume's container, as the guest names it.
    public var volume: String
    public var partitionSize: UInt64
    public var volumeSize: UInt64
    public var volumeFree: UInt64
    // The bytes after the system partition's end, up to the disk's end, that no partition holds.
    public var spaceAfter: UInt64
    public var recovery: Recovery?

    public init(
        result: Result, reason: String? = nil, diskSize: UInt64 = 0, volume: String = "", partitionSize: UInt64 = 0,
        volumeSize: UInt64 = 0, volumeFree: UInt64 = 0, spaceAfter: UInt64 = 0, recovery: Recovery? = nil
    ) {
        self.result = result
        self.reason = reason
        self.diskSize = diskSize
        self.volume = volume
        self.partitionSize = partitionSize
        self.volumeSize = volumeSize
        self.volumeFree = volumeFree
        self.spaceAfter = spaceAfter
        self.recovery = recovery
    }

    public static let maximumReason = 512
    public static let maximumVolume = 64
}

// Why the guest's system volume did not grow, where the guest gave no words of its own.
public indirect enum PartitionGrowthFailure: Codable, Hashable, Sendable, Worded {
    case notReady
    case cannotGrow
    case toolFailed
    case noAnswer(FailureReason)
    case guestSees(diskSize: UInt64, expected: UInt64)
    case spaceAfterPartition(UInt64)
    case volume(size: UInt64, partitionSize: UInt64)

    public func description(in words: Wording) -> String {
        switch self {
        case .notReady: words("the guest is not ready")
        case .cannotGrow: words("the guest cannot grow its system volume")
        case .toolFailed: words("a tool in the guest failed")
        case .noAnswer(let reason): words("the guest agent did not answer: \(words.reason(reason))")
        case .guestSees(let size, let expected):
            words("the guest sees a disk of \(words.binarySize(size)), not \(words.binarySize(expected))")
        case .spaceAfterPartition(let size):
            words("\(words.binarySize(size)) after the guest's system partition is in no partition")
        case .volume(let size, let partitionSize):
            words(
                """
                the guest's system volume is \(words.binarySize(size)) of its \(words.binarySize(partitionSize)) \
                partition
                """)
        }
    }
}
