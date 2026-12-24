import Foundation
import OSMatesDomain

// Permissions, questions and what a session may do (ADR-0282). The person reads and changes grants; only the app
// lists and answers questions; an agent's session waits for its own questions and reads its own access.
public protocol AgentAccessService: Sendable {
    func permissions() async throws -> AgentPermissions
    func grant(_ request: GrantRequest) async throws -> PermissionGrant
    // Returns how many grants went.
    func revoke(_ request: RevokeRequest) async throws -> Int
    // Questions after `sequence`, open or answered, waiting up to `wait` for the first.
    func approvals(after sequence: UInt64?, waiting wait: Duration) async throws -> [ApprovalRequest]
    func answer(_ id: ApprovalID, with answer: ApprovalAnswer) async throws
    // By a paired device or a browser, which the others are told of.
    func answer(_ id: ApprovalID, with answer: ApprovalAnswer, by device: DeviceReference) async throws
    // Whether the question is over. One nothing waits for ends after 30 seconds, unless the last wait keeps it open.
    func waitForApproval(_ id: ApprovalID, waiting wait: Duration, keepingOpen: Bool) async throws -> Bool
    // What this session's client may do with each machine.
    func machineAccess() async throws -> [VirtualMachineID: MachineAccess]
}

extension AgentAccessService {
    public func answer(_ id: ApprovalID, with answer: ApprovalAnswer, by device: DeviceReference) async throws {
        try await self.answer(id, with: answer)
    }
}

// What the person sees of agents: the clients, the grants and the questions open now.
public struct AgentPermissions: Codable, Hashable, Sendable {
    public var clients: [KnownClient]
    public var grants: [PermissionGrant]
    public var questions: [ApprovalRequest]
    // Names of the machines grants and questions name, by identifier.
    public var machineNames: [VirtualMachineID: String]
    // Machines a client may use because it made them (ADR-0107 point 5).
    public var made: [MadeMachine]

    public init(
        clients: [KnownClient] = [], grants: [PermissionGrant] = [], questions: [ApprovalRequest] = [],
        machineNames: [VirtualMachineID: String] = [:], made: [MadeMachine] = []
    ) {
        self.clients = clients
        self.grants = grants
        self.questions = questions
        self.machineNames = machineNames
        self.made = made
    }
}

public struct MadeMachine: Codable, Hashable, Sendable {
    public var machine: VirtualMachineID
    // The client's key.
    public var client: String

    public init(machine: VirtualMachineID, client: String) {
        self.machine = machine
        self.client = client
    }
}

// `guest` names the programs in the machine a grant or a revocation targets, never a program called so, which its key
// or path names instead (ADR-0131).
public enum GuestClient {
    public static let name = "guest"
}

public struct RevokeRequest: Codable, Hashable, Sendable {
    // As a grant names it, and every client a name fits.
    public var client: String
    // Nil takes everything.
    public var target: PermissionTarget?

    public init(client: String, target: PermissionTarget? = nil) {
        self.client = client
        self.target = target
    }
}
