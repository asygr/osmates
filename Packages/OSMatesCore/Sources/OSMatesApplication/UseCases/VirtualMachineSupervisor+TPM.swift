import Foundation
import OSMatesDomain

extension VirtualMachineSupervisor: TPMKeyService {
    // A shut-down library machine, in its settings turn, so that no start goes between the checks and the change. One
    // whose `roam enable` stopped here is let too: its key protector is still this Mac's own (ADR-0260 point 16).
    public func authorizeTPM(of name: String, with authorization: TPMAuthorization, recoveryKey: Data?) async throws {
        let found = try await library.machine(named: name)
        let turn = Turn(machine: found.id, kind: .settings)
        await waitForTurn(turn)
        defer { endTurn(turn) }
        let machine = try await library.machine(named: name)
        try refuseWhileBusy(machine.id, name: machine.name)
        let enableStopped = await isEnableStopped(machine)
        if !enableStopped {
            try await refuseParked(machine)
        }
        if isActive(machine.id) || waitingStatus(of: machine) != nil {
            throw ServiceError.machineRunning(machine.name)
        }
        try await refuseHeldElsewhere(machine)
        try await library.authorize(
            machine, with: authorization, recoveryKey: recoveryKey, enableStopped: enableStopped)
        if let changed = await library.machine(id: machine.id) {
            append(.settingsChanged, for: changed.id, name: changed.name, configuration: changed)
        }
    }

    // Roaming's record says so, and no enable or other roaming change holds it now.
    private func isEnableStopped(_ machine: MachineConfiguration) async -> Bool {
        guard machine.roaming != nil, let roamingRuns else { return false }
        do {
            try await roamingRuns.refuseElsewhere(machine)
        } catch ServiceError.roaming(.enableStopped) {
            return true
        } catch {}
        return false
    }

    public func createRecoveryKey(_ recipient: RecoveryRecipient) async throws -> RecoveryKeyResealing {
        try await library.setRecoveryRecipient(recipient)
    }

    public func dismissRecoveryKeyOffer() async throws {
        await library.dismissRecoveryKeyOffer()
    }
}
