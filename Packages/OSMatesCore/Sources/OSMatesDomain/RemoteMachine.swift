import Foundation

// A machine of a paired Mac, read only: its state and who drives it.
public struct RemoteMachine: Codable, Hashable, Sendable, Identifiable {
    // The bytes of the id or the name a device's request names one by.
    public static let maximumReference = 256

    public var id: VirtualMachineID
    public var name: String
    public var state: VirtualMachineState
    public var system: GuestOperatingSystem?
    public var control: ControlSummary?
    // Which keys Send Keys offers (ADR-0048, ADR-0175); nil for a machine started from a spec file.
    public var engine: VirtualMachineEngineKind?
    public var acceleratedGraphics: Bool?
    public var shutDownRequest: ShutDownRequest?

    public init(
        id: VirtualMachineID, name: String, state: VirtualMachineState, system: GuestOperatingSystem? = nil,
        control: ControlSummary? = nil, engine: VirtualMachineEngineKind? = nil, acceleratedGraphics: Bool? = nil,
        shutDownRequest: ShutDownRequest? = nil
    ) {
        self.id = id
        self.name = name
        self.state = state
        self.system = system
        self.control = control
        self.engine = engine
        self.acceleratedGraphics = acceleratedGraphics
        self.shutDownRequest = shutDownRequest
    }

    public init(_ listed: ListedMachine) {
        self.init(
            id: listed.id, name: listed.status.name, state: listed.status.state,
            system: listed.configuration?.operatingSystem, control: listed.status.control,
            engine: listed.configuration?.engine, acceleratedGraphics: listed.configuration?.acceleratedGraphics,
            shutDownRequest: listed.status.shutDownRequest)
    }

    var isWithinBounds: Bool {
        name.utf8.count <= 1024 && (control.map { $0.holder.utf8.count <= 1024 && $0.name.utf8.count <= 1024 } ?? true)
    }
}

// From a paired Mac's window (ADR-0151 point 1).
public enum RemoteMachinePower: String, Codable, Hashable, Sendable, CaseIterable {
    case start
    case shutDown
    case suspend
}

// For the question the paired Mac asks as the machine's window does (ADR-0079).
public struct RemoteSessionUndo: Codable, Hashable, Sendable {
    public var snapshot: UUID
    public var createdAt: Date
    public var agent: String?
    public var savedFirst: SavedBeforeRevert?

    public init(snapshot: UUID, createdAt: Date, agent: String?, savedFirst: SavedBeforeRevert?) {
        self.snapshot = snapshot
        self.createdAt = createdAt
        self.agent = agent
        self.savedFirst = savedFirst
    }

    public init(_ record: SnapshotRecord, savedFirst: SavedBeforeRevert?) {
        self.init(
            snapshot: record.id, createdAt: record.createdAt, agent: record.session?.clientName,
            savedFirst: savedFirst)
    }

    var isWithinBounds: Bool {
        guard (agent?.utf8.count ?? 0) <= 1024 else { return false }
        guard case .nothing(let reason) = savedFirst else { return true }
        switch reason {
        case .person, .hostAsleep: return true
        case .volumeFull(let path), .volumeLow(let path, _): return path.utf8.count <= 4096
        case .tpmStateUnsaved(let path, let why): return path.utf8.count <= 4096 && why.utf8.count <= 2048
        }
    }
}
