import Foundation

public struct SnapshotRecord: Codable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var name: String
    public var createdAt: Date
    public var includesMemory: Bool
    // Restoring memory saved on another macOS build can fail; the disk can always be reverted.
    public var hostBuild: String?
    // Taken of a running machine, without its memory, whose guest agent did not write the guest's cached data to its
    // disks first: it holds what was on the disks, as after a power cut.
    public var isCrashConsistent: Bool
    // Why it was taken, the machine's hardware then, and whether retention leaves it alone (ADR-0079).
    public var origin: SnapshotOrigin
    public var hardware: MachineHardware
    public var isKept: Bool
    // Its memory was saved from a run without the machine's network device, and is restored without it (ADR-0078).
    public var withoutNetwork: Bool
    // A growth its guest had yet to make, which a revert and a clone of it take with its disk size (ADR-0088).
    public var partitionGrowth: PartitionGrowth?
    // Whether its memory was saved from a run with the first-run tools, a macOS machine's share or an imported Windows
    // machine's disc, which its restore needs; nil had them (ADR-0093 point 13, ADR-0117).
    public var guestTools: Bool?
    // The machine's Windows driver record, which a revert and a clone of it take (ADR-0114).
    public var windowsDrivers: WindowsDriverRecord?
    // Whether a Linux machine's memory was saved from a run with Rosetta's share, which its restore has too; nil had
    // none (ADR-0134).
    public var rosetta: Bool?
    // What the run its memory was saved from on Virtualization.framework played and recorded, which its restore has too
    // (ADR-0144 point 8).
    public var frameworkSound: FrameworkSound?
    // The path its memory was saved on, which its restore keeps (ADR-0086 decision 3). Every save with memory records
    // it, and a record with memory does not decode without it; nil without memory.
    public var networkPath: SavedNetworkPath?
    // The disc in drive 1 when its memory was saved, which its revert and a clone of it put back with the saved drive;
    // nil without memory or without a disc (ADR-0152).
    public var disc: URL?
    // Nil only where it does not apply: without memory, on the engine, or without drives (ADR-0152).
    public var discController: Bool?
    // Whether the Android run its memory was saved from had its camera's device, which its restore has too; nil had none
    // (ADR-0296).
    public var cameraDevice: Bool?
    // The firmware build whose firmware.fd the snapshot holds, which its revert and a clone of it take (ADR-0172).
    public var firmware: FirmwareRecord?
    // The Android image its system disk holds, which its revert and a clone of it take (ADR-0299).
    public var android: ImageSource?

    public init(
        id: UUID = UUID(), name: String, createdAt: Date = .now, includesMemory: Bool, hostBuild: String? = nil,
        isCrashConsistent: Bool = false, origin: SnapshotOrigin = .manual, hardware: MachineHardware,
        isKept: Bool = false, withoutNetwork: Bool = false, partitionGrowth: PartitionGrowth? = nil,
        windowsDrivers: WindowsDriverRecord? = nil, networkPath: SavedNetworkPath? = nil, disc: URL? = nil
    ) {
        self.id = id
        self.name = name
        // manifest.json keeps whole seconds.
        self.createdAt = Date(timeIntervalSince1970: createdAt.timeIntervalSince1970.rounded(.down))
        self.includesMemory = includesMemory
        self.hostBuild = hostBuild
        self.isCrashConsistent = isCrashConsistent
        self.origin = origin
        self.hardware = hardware
        self.isKept = isKept
        self.withoutNetwork = withoutNetwork
        self.partitionGrowth = partitionGrowth
        self.windowsDrivers = windowsDrivers
        self.networkPath = networkPath
        self.disc = disc
    }

    // Taken as an agent's session began on the machine, which Undo Agent Session returns to (ADR-0077 point 10).
    public var session: AgentSessionMark? {
        get { origin.session }
        set {
            if let newValue {
                origin = .agentSession(newValue)
            } else if origin.session != nil {
                origin = .manual
            }
        }
    }

    // Before claude-code, 2026-10-24 10:41
    public static func sessionName(for client: String, at date: Date, in words: Wording = .english) -> String {
        fitted(GuestText.printable(client)) { words("Before \($0), \(minute(date))") }
    }

    // Before Claude Code, 2026-11-10 09:14 (ADR-0163)
    public static func codeSessionName(for agent: CodingAgent, at date: Date, in words: Wording = .english) -> String {
        fitted(agent.title) { words("Before \($0), \(minute(date))") }
    }

    // Before Windows drivers virtio-win 0.1.302 and WinFsp 2.2, 2026-11-02 09:14 (ADR-0114)
    public static func driversName(for set: String, at date: Date, in words: Wording = .english) -> String {
        fitted(set) { words("Before Windows drivers \($0), \(minute(date))") }
    }

    // Asked by root, 2026-10-31 10:02: a snapshot a program in the guest took without a name, which several may share
    // (ADR-0131).
    public static func guestName(account: String, at date: Date) -> String {
        fitted(GuestText.printable(account)) { "Asked by \($0), \(minute(date))" }
    }

    // The name cut short to leave the minute within a snapshot name's length.
    private static func fitted(_ name: String, in sentence: (String) -> String) -> String {
        let over = sentence(name).count - maximumNameLength
        return over > 0 ? sentence(String(name.dropLast(over + 1)) + "…") : sentence(name)
    }

    private static func minute(_ date: Date) -> String {
        date.formatted(
            Date.VerbatimFormatStyle(
                format:
                    "\(year: .defaultDigits)-\(month: .twoDigits)-\(day: .twoDigits) \(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)):\(minute: .twoDigits)",
                timeZone: .current, calendar: Calendar(identifier: .gregorian)))
    }

    // An automatic snapshot is saved under its English name, which the command line and MCP find it by; the app words
    // the origin instead, unless the person renamed it (ADR-0275).
    public func name(in words: Wording) -> String {
        origin.name(name, in: words)
    }

    // What it holds, in a few words.
    public var contents: String { contents(in: .english) }

    public func contents(in words: Wording) -> String {
        includesMemory
            ? words("memory and disk") : isCrashConsistent ? words("disk, as after a power cut") : words("disk")
    }

    // What to know before relying on it, if anything.
    public var caveat: String? { caveat(in: .english) }

    public func caveat(in words: Wording) -> String? {
        isCrashConsistent
            ? words(
                """
                The guest agent did not write the guest's cached data out first, so it holds only what was on the disks, \
                as after a power cut.
                """)
            : nil
    }

    public static let maximumNameLength = 100

    public func validate() throws {
        try Self.validate(name: name)
    }

    public static func validate(name: String) throws {
        guard !name.trimmingCharacters(in: .whitespaces).isEmpty, name.count <= maximumNameLength else {
            throw SnapshotError.invalidName(name)
        }
    }

    public func encoded() throws -> Data {
        let encoder = JSONEncoder.sortedPretty()
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(self)
    }

    public static func decode(_ data: Data) throws -> SnapshotRecord {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let record = try decoder.decode(SnapshotRecord.self, from: data)
        guard !record.includesMemory || record.networkPath != nil else {
            throw DecodingError.keyNotFound(
                CodingKeys.networkPath,
                DecodingError.Context(
                    codingPath: [], debugDescription: "A snapshot with memory names its network path."))
        }
        return record
    }
}

// Why a snapshot was taken. Every origin but `manual`, the person's, is automatic, and retention keeps a number of each
// (ADR-0079).
public enum SnapshotOrigin: Codable, Hashable, Sendable {
    case manual
    // As an agent's session took the machine's lease: whose session, and when it ended (ADR-0077 point 10).
    case agentSession(AgentSessionMark)
    // Asked for by an agent through `vm_snapshot` or `osmates agent`, named by its client; kept by the policy's Keep,
    // so that an agent cannot fill the Mac's disk (ADR-0079).
    case agent(client: String)
    // Before a revert to `target`; `undoing` names the client whose session the revert undoes.
    case beforeRevert(target: String, undoing: String?)
    case schedule(SnapshotSchedule)
    // Before the machine's first start on `to`'s version, after `from` last ran it (ADR-0094).
    case beforeUpdate(from: AppBuild, to: AppBuild)
    // Before the start that installs the app's Windows driver set, named by the set's name (ADR-0114).
    case beforeDrivers(set: String, at: Date)
    // Asked for by a program in the guest, run by `account` there; and saved before such a program's revert to
    // `target`. Each is kept apart from the person's and sessions' snapshots (ADR-0131).
    case guest(account: String)
    case beforeGuestRevert(target: String)
    // As `osmates code` opened a session of `agent` on the machine, which `osmates code --undo` returns to (ADR-0163).
    case codeSession(agent: CodingAgent, at: Date)
    // While Software Update offered a macOS machine an update that restarts it, or before Update macOS… installed one
    // (ADR-0133).
    case beforeMacOSUpdate(MacOSUpdateMark)
    // Before the person's firmware update of a Windows machine, from the recorded build when firmware.fd is it
    // (ADR-0172).
    case beforeFirmwareUpdate(from: String?, to: String)
    // A roaming machine's checkpoint this Mac sent, and one it received, with the pointer's sequence (ADR-0260 points
    // 8 and 9).
    case checkpoint(sequence: UInt64)
    case received(sequence: UInt64)

    public enum Kind: String, Codable, Hashable, Sendable, CaseIterable {
        case manual, agentSession, agent, beforeRevert, schedule, beforeUpdate, beforeDrivers, guest, beforeGuestRevert
        case codeSession, beforeMacOSUpdate, beforeFirmwareUpdate, checkpoint, received
    }

    public var kind: Kind {
        switch self {
        case .manual: .manual
        case .agentSession: .agentSession
        case .agent: .agent
        case .beforeRevert: .beforeRevert
        case .schedule: .schedule
        case .beforeUpdate: .beforeUpdate
        case .beforeDrivers: .beforeDrivers
        case .guest: .guest
        case .beforeGuestRevert: .beforeGuestRevert
        case .codeSession: .codeSession
        case .beforeMacOSUpdate: .beforeMacOSUpdate
        case .beforeFirmwareUpdate: .beforeFirmwareUpdate
        case .checkpoint: .checkpoint
        case .received: .received
        }
    }

    public var isAutomatic: Bool {
        kind != .manual
    }

    public var session: AgentSessionMark? {
        if case .agentSession(let mark) = self { mark } else { nil }
    }

    public var macOSUpdate: MacOSUpdateMark? {
        if case .beforeMacOSUpdate(let mark) = self { mark } else { nil }
    }

    // A name the person gave stays as they wrote it. The saved minute is the clock's of the time zone the Mac was in.
    func name(_ name: String, in words: Wording) -> String {
        guard let english = automaticName, Self.anyMinute(name) == Self.anyMinute(english) else { return name }
        return automaticName(in: words) ?? name
    }

    // Whether the name is the one a snapshot of this origin gets by itself.
    func gave(_ name: String) -> Bool {
        let given: String? =
            if case .guest(let account) = self {
                SnapshotRecord.guestName(account: account, at: .distantPast)
            } else {
                automaticName
            }
        return given.map { Self.anyMinute($0) == Self.anyMinute(name) } ?? false
    }

    private static func anyMinute(_ name: String) -> String {
        name.replacing(/, \d+-\d{2}-\d{2} \d{2}:\d{2}$/, with: ", 0000-00-00 00:00")
    }

    // The name an automatic snapshot gets, within a snapshot name's length.
    public var automaticName: String? { automaticName(in: .english) }

    public func automaticName(in words: Wording) -> String? {
        let name: String? =
            switch self {
            case .manual, .agent: nil
            case .agentSession(let mark):
                SnapshotRecord.sessionName(for: mark.clientName, at: mark.startedAt, in: words)
            case .beforeRevert(_, let client?): words("Before undoing \(client) session")
            case .beforeRevert(let target, nil): words("Before reverting to \(target)")
            case .schedule(.hourly): words("Hourly snapshot")
            case .schedule(.daily): words("Daily snapshot")
            case .schedule(.never): words("Scheduled snapshot")
            case .beforeUpdate(_, let to): words("Before OSMates \(to.version)")
            case .beforeDrivers(let set, let date): SnapshotRecord.driversName(for: set, at: date, in: words)
            case .guest: nil
            case .beforeGuestRevert(let target): words("Before a program in the machine reverted to \(target)")
            case .codeSession(let agent, let date): SnapshotRecord.codeSessionName(for: agent, at: date, in: words)
            case .beforeMacOSUpdate(let mark): mark.snapshotName(in: words)
            case .beforeFirmwareUpdate(_, let to): words("Before firmware \(to)")
            case .checkpoint(let sequence): words("Checkpoint \(String(sequence))")
            case .received(let sequence): words("Checkpoint \(String(sequence)) received")
            }
        return name.map { String($0.prefix(SnapshotRecord.maximumNameLength)) }
    }
}

// The hardware a machine had when a snapshot was taken, from its configuration (ADR-0079), and an engine machine's
// processor (ADR-0096).
public struct MachineHardware: Codable, Hashable, Sendable {
    public var cpuCount: Int
    public var memorySize: UInt64
    public var diskSize: UInt64
    public var display: DisplaySpec?
    public var processor: ProcessorModel?
    // Saved memory holds the processors' state with or without it (ADR-0205).
    public var nestedVirtualization: Bool?

    public init(
        cpuCount: Int, memorySize: UInt64, diskSize: UInt64, display: DisplaySpec?, processor: ProcessorModel? = nil,
        nestedVirtualization: Bool? = nil
    ) {
        self.cpuCount = cpuCount
        self.memorySize = memorySize
        self.diskSize = diskSize
        self.display = display
        self.processor = processor
        self.nestedVirtualization = nestedVirtualization
    }
}

// A snapshot as a listing gives it; what deleting it frees only when the listing asks (ADR-0079).
public struct SnapshotDetails: Codable, Hashable, Sendable, Identifiable {
    public var record: SnapshotRecord
    // Blocks no other file shares; blocks two snapshots share count for neither, so it is a lower bound.
    public var reclaimableBytes: UInt64?
    public var savedStateBytes: UInt64?
    public var hasScreen: Bool
    // What its folder's files take, blocks they share with the disk included; nil when it could not be read
    // (ADR-0124).
    public var space: SpaceUsage?

    public init(
        record: SnapshotRecord, reclaimableBytes: UInt64?, savedStateBytes: UInt64? = nil, hasScreen: Bool,
        space: SpaceUsage? = nil
    ) {
        self.record = record
        self.reclaimableBytes = reclaimableBytes
        self.savedStateBytes = savedStateBytes
        self.hasScreen = hasScreen
        self.space = space
    }

    public var id: UUID { record.id }
}

// A change of a snapshot's name or of whether it is kept.
public struct SnapshotEdit: Codable, Hashable, Sendable {
    public var name: String?
    public var isKept: Bool?

    public init(name: String? = nil, isKept: Bool? = nil) {
        self.name = name
        self.isKept = isKept
    }
}

extension Array where Element == SnapshotRecord {
    // The snapshots programs in the guest took, the only ones they list and revert to (ADR-0131).
    public var takenByGuest: [SnapshotRecord] {
        filter { $0.origin.kind == .guest }
    }

    // By identifier, or by a name only one snapshot has (ADR-0079).
    public func find(_ name: String) throws -> SnapshotRecord {
        if let byID = first(where: { $0.id.uuidString.caseInsensitiveCompare(name) == .orderedSame }) {
            return byID
        }
        let named = filter { $0.name == name }
        guard let snapshot = named.first else { throw SnapshotError.noSuchSnapshot(name) }
        guard named.count == 1 else { throw SnapshotError.ambiguousName(name, named.map(\.id)) }
        return snapshot
    }
}

// Whose session a snapshot was taken for, and when that session ended on the machine.
public struct AgentSessionMark: Codable, Hashable, Sendable {
    public var clientKey: String
    public var clientName: String
    public var session: AgentSessionID
    public var startedAt: Date
    public var endedAt: Date?

    public init(clientKey: String, clientName: String, session: AgentSessionID, startedAt: Date, endedAt: Date? = nil) {
        self.clientKey = clientKey
        self.clientName = clientName
        self.session = session
        self.startedAt = Date(timeIntervalSince1970: startedAt.timeIntervalSince1970.rounded(.down))
        self.endedAt = endedAt.map { Date(timeIntervalSince1970: $0.timeIntervalSince1970.rounded(.down)) }
    }

    public var isLive: Bool { endedAt == nil }
}

public struct SnapshotFiles: Hashable, Sendable {
    public let url: URL

    public init(url: URL) {
        self.url = url
    }

    public var manifest: URL { url.appending(path: "manifest.json") }
    public var rootDisk: URL { url.appending(path: "disk.img") }
    public var variableStore: URL { url.appending(path: "nvram.bin") }
    public var savedState: SavedStateFiles { SavedStateFiles(url: url) }
    public var auxiliaryStorage: URL { url.appending(path: "auxiliary-storage.bin") }
    public var tpmState: URL { url.appending(path: "tpm", directoryHint: .isDirectory) }
    public var realTimeClock: URL { url.appending(path: "clock") }
    // A Windows machine's firmware code, which its TPM measured (ADR-0172).
    public var firmwareCode: URL { url.appending(path: "firmware.fd") }
    // A disk an import brought, from 2 on (ADR-0147 point 7).
    public func dataDisk(_ number: Int) -> URL { url.appending(path: MachineBundle.dataDiskName(number)) }
    // The display when it was taken, in the host's encoding (ADR-0079).
    public var screen: URL { url.appending(path: "screen.png") }
}

// What a running machine's snapshot took: whether its disks are whole, and the path its memory was saved on, which
// the worker knows at the save and every snapshot with memory records (ADR-0086 decision 3).
public struct SnapshotTaken: Codable, Hashable, Sendable {
    public var isWhole: Bool
    public var networkPath: SavedNetworkPath?
    // Drive 1's disc as the worker had it at the save, which no disc change overlaps (ADR-0152).
    public var disc: URL?
    // The engine's marks of a roaming machine, copied once the disks were cloned (ADR-0260 point 18).
    public var changes: DiskChanges?

    public init(isWhole: Bool, networkPath: SavedNetworkPath? = nil, disc: URL? = nil, changes: DiskChanges? = nil) {
        self.isWhole = isWhole
        self.networkPath = networkPath
        self.disc = disc
        self.changes = changes
    }
}

// A running machine's saved state, in a snapshot's folder: each engine's own files (ADR-0013, ADR-0064).
public struct SavedStateFiles: Hashable, Sendable {
    public let url: URL

    public init(url: URL) {
        self.url = url
    }

    public var memory: URL { url.appending(path: "memory.bin") }
    public var machineState: URL { url.appending(path: "machine.plist") }
    public var virtualizationState: URL { url.appending(path: "state.vzvmsave") }
    // Virtualization.framework restores memory only into the machine identifier it was saved with, which a spec without
    // an identifier file keeps here (ADR-0064 point 16).
    public var machineIdentifier: URL { url.appending(path: "machine-identifier.bin") }

    // Of the volume's space for important use (ADR-0064 point 14).
    public static func spaceNeeded(forMemory memorySize: UInt64) -> UInt64 {
        memorySize + (1 << 30)
    }
}

extension MachineBundle {
    public var snapshots: URL { url.appending(path: "snapshots", directoryHint: .isDirectory) }

    public func snapshot(_ id: UUID) -> SnapshotFiles {
        SnapshotFiles(url: snapshots.appending(path: id.uuidString, directoryHint: .isDirectory))
    }

    public func stagedSnapshot(_ id: UUID) -> SnapshotFiles {
        SnapshotFiles(url: snapshots.appending(path: ".\(id.uuidString).creating", directoryHint: .isDirectory))
    }
}

public enum SnapshotError: Error, Codable, Hashable, Sendable {
    case invalidName(String)
    case noSuchSnapshot(String)
    case ambiguousName(String, [UUID])
}

extension SnapshotError: Worded {
    public func description(in words: Wording) -> String {
        switch self {
        case .invalidName(let name): words("\"\(name)\" is not a valid snapshot name: use 1 to 100 characters.")
        case .noSuchSnapshot(let name): words("There is no snapshot \(name).")
        case .ambiguousName(let name, let ids):
            words(
                """
                \(ids.count) snapshots are named "\(name)"; name one by its identifier: \
                \(ids.map(\.uuidString).joined(separator: ", ")).
                """)
        }
    }
}

extension SnapshotOrigin: EncodedCases {
    public var encodedCase: Kind { kind }
}

extension SnapshotOrigin {
    public init(from decoder: any Decoder) throws {
        let coded = try CaseDecoder<EncodedCase>(decoder)
        switch coded.name {
        case .manual: self = .manual
        case .agentSession: self = .agentSession(try coded.value("session"))
        case .agent: self = .agent(client: try coded.value("client"))
        case .beforeRevert:
            self = .beforeRevert(target: try coded.value("target"), undoing: try coded.optional("undoing"))
        case .schedule: self = .schedule(try coded.value("schedule"))
        case .beforeUpdate: self = .beforeUpdate(from: try coded.value("from"), to: try coded.value("to"))
        case .beforeDrivers: self = .beforeDrivers(set: try coded.value("set"), at: try coded.value("at"))
        case .guest: self = .guest(account: try coded.value("account"))
        case .beforeGuestRevert: self = .beforeGuestRevert(target: try coded.value("target"))
        case .codeSession: self = .codeSession(agent: try coded.value("agent"), at: try coded.value("at"))
        case .beforeMacOSUpdate: self = .beforeMacOSUpdate(try coded.value("update"))
        case .beforeFirmwareUpdate:
            self = .beforeFirmwareUpdate(from: try coded.optional("from"), to: try coded.value("to"))
        case .checkpoint: self = .checkpoint(sequence: try coded.value("sequence"))
        case .received: self = .received(sequence: try coded.value("sequence"))
        }
    }

    public func encode(to encoder: any Encoder) throws {
        switch self {
        case .manual: try CaseEncoder.name(encodedCase, to: encoder)
        case .agentSession(let session):
            var values = CaseEncoder.values(encodedCase, to: encoder)
            try values.encode(session, "session")
        case .agent(let client):
            var values = CaseEncoder.values(encodedCase, to: encoder)
            try values.encode(client, "client")
        case .beforeRevert(let target, let undoing):
            var values = CaseEncoder.values(encodedCase, to: encoder)
            try values.encode(target, "target")
            try values.encodeIfPresent(undoing, "undoing")
        case .schedule(let schedule):
            var values = CaseEncoder.values(encodedCase, to: encoder)
            try values.encode(schedule, "schedule")
        case .beforeUpdate(let from, let to):
            var values = CaseEncoder.values(encodedCase, to: encoder)
            try values.encode(from, "from")
            try values.encode(to, "to")
        case .beforeDrivers(let set, let at):
            var values = CaseEncoder.values(encodedCase, to: encoder)
            try values.encode(set, "set")
            try values.encode(at, "at")
        case .guest(let account):
            var values = CaseEncoder.values(encodedCase, to: encoder)
            try values.encode(account, "account")
        case .beforeGuestRevert(let target):
            var values = CaseEncoder.values(encodedCase, to: encoder)
            try values.encode(target, "target")
        case .codeSession(let agent, let at):
            var values = CaseEncoder.values(encodedCase, to: encoder)
            try values.encode(agent, "agent")
            try values.encode(at, "at")
        case .beforeMacOSUpdate(let update):
            var values = CaseEncoder.values(encodedCase, to: encoder)
            try values.encode(update, "update")
        case .beforeFirmwareUpdate(let from, let to):
            var values = CaseEncoder.values(encodedCase, to: encoder)
            try values.encodeIfPresent(from, "from")
            try values.encode(to, "to")
        case .checkpoint(let sequence), .received(let sequence):
            var values = CaseEncoder.values(encodedCase, to: encoder)
            try values.encode(sequence, "sequence")
        }
    }
}
