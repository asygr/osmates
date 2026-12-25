import Foundation

// A machine of another Mac: its state and who drives it.
public struct RemoteMachine: Codable, Hashable, Sendable, Identifiable {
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
}

// From another Mac's window.
public enum RemoteMachinePower: String, Codable, Hashable, Sendable, CaseIterable {
    case start
    case shutDown
    case suspend
}

// For the question another Mac's window asks as the machine's own does (ADR-0079).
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
}
