import Foundation
import OSMatesApplication
import OSMatesDomain
import Synchronization

// Records the grants and revokes the app sent, which fail on demand. A revoke changes what it lists, as osmatesd's
// does; a grant does not.
public final class FakeAgentAccess: AgentAccessService, Sendable {
    private struct State {
        var permissions = AgentPermissions()
        var grants: [GrantRequest] = []
        var revokes: [RevokeRequest] = []
        var failure: ServiceError?
        var holdsReads = false
        var heldReads: [CheckedContinuation<Void, Never>] = []
    }

    private let state = Mutex(State())

    public init(_ permissions: AgentPermissions = AgentPermissions()) {
        state.withLock { $0.permissions = permissions }
    }

    public var permissionsShown: AgentPermissions {
        get { state.withLock { $0.permissions } }
        set { state.withLock { $0.permissions = newValue } }
    }

    public var grants: [GrantRequest] {
        state.withLock { $0.grants }
    }

    public var revokes: [RevokeRequest] {
        state.withLock { $0.revokes }
    }

    // Every request fails with this error; nil answers again.
    public func fail(_ error: ServiceError?) {
        state.withLock { $0.failure = error }
    }

    // While true, a read waits until `releaseRead()`; reads already waiting go on waiting once it is false.
    public var holdsReads: Bool {
        get { state.withLock { $0.holdsReads } }
        set { state.withLock { $0.holdsReads = newValue } }
    }

    public var heldReads: Int {
        state.withLock { $0.heldReads.count }
    }

    // The read that waited longest goes on.
    public func releaseRead() {
        let held = state.withLock { $0.heldReads.isEmpty ? nil : $0.heldReads.removeFirst() }
        held?.resume()
    }

    public func permissions() async throws -> AgentPermissions {
        await withCheckedContinuation { continuation in
            let goesOn = state.withLock { state in
                guard state.holdsReads else { return true }
                state.heldReads.append(continuation)
                return false
            }
            if goesOn {
                continuation.resume()
            }
        }
        return try state.withLock { state in
            if let failure = state.failure { throw failure }
            return state.permissions
        }
    }

    public func grant(_ request: GrantRequest) async throws -> PermissionGrant {
        try state.withLock { state in
            if let failure = state.failure { throw failure }
            state.grants.append(request)
            let client = AgentClient(key: request.client, kind: .team, name: request.client)
            return try PermissionGrant(
                to: client, on: request.target, viewOnly: request.viewOnly, for: request.duration)
        }
    }

    public func revoke(_ request: RevokeRequest) async throws -> Int {
        try state.withLock { state in
            if let failure = state.failure { throw failure }
            state.revokes.append(request)
            let before = state.permissions.grants.count
            state.permissions.grants.removeAll {
                $0.clientKey == request.client && (request.target ?? $0.target) == $0.target
            }
            state.permissions.made.removeAll {
                $0.client == request.client && (request.target ?? .machine($0.machine)) == .machine($0.machine)
            }
            return before - state.permissions.grants.count
        }
    }

    public func approvals(after sequence: UInt64?, waiting wait: Duration) async throws -> [ApprovalRequest] {
        state.withLock { $0.permissions.questions }
    }

    public func answer(_ id: ApprovalID, with answer: ApprovalAnswer) async throws {}

    public func waitForApproval(_ id: ApprovalID, waiting wait: Duration, keepingOpen: Bool) async throws -> Bool {
        true
    }

    public func machineAccess() async throws -> [VirtualMachineID: MachineAccess] {
        [:]
    }
}
