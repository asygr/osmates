import Foundation
import OSMatesDomain

// A roaming machine starts only on its Mac, while nothing holds it and no write of a park is unresolved (ADR-0260
// points 9, 11, 12 and 24). A read that fails leaves the record to decide.
extension Roaming: RoamingRuns, MachineEventSink {
    static let runningRead = Duration.seconds(15 * 60)

    public func allowStart(_ machine: MachineConfiguration) async throws {
        guard let roaming = machine.roaming else { return }
        try refuseElsewhere(machine)
        if machineWork == 0 {
            do {
                try await onMachineTail { try await self.readPointer(of: roaming, name: machine.name) }
            } catch {
                log("\(machine.name)'s pointer wasn't read before its start: \(error)")
            }
        }
        try refuseElsewhere(machine)
        try refuseUnresolved(machine, roaming)
    }

    // A run, a disk growth or a revert changes the disks, and is refused where a start is, the pointer left unread: a
    // park that holds the machine, or wrote its pointer and then stopped, leaves them as its checkpoint took them.
    public func noteRun(of machine: MachineConfiguration) async throws {
        if let roaming = machine.roaming {
            try refuseElsewhere(machine)
            try refuseUnresolved(machine, roaming)
        }
        try await bundles?.noteRun(machine.id)
    }

    public func refuseElsewhere(_ machine: MachineConfiguration) throws {
        guard let roaming = machine.roaming else { return }
        guard !holding.contains(roaming.roamingID) else {
            throw ServiceError.roaming(.parked(machine: machine.name))
        }
        switch try standing(roaming) {
        case .here: break
        case .enabling: throw ServiceError.roaming(.enableStopped(store: roaming.store, machine: machine.name))
        case .parking, .arriving, .parked: throw ServiceError.roaming(.parked(machine: machine.name))
        case .fork: throw ServiceError.roaming(.movedAway(store: roaming.store, machine: machine.name, to: nil))
        }
    }

    // A park that may have landed: another Mac may have the machine.
    private func refuseUnresolved(_ machine: MachineConfiguration, _ roaming: MachineRoaming) throws {
        let record = try stores().first { $0.name == roaming.store }?.machine(roaming.roamingID)
        guard record?.unresolved.contains(where: { $0.kind == .park }) != true else {
            throw ServiceError.roaming(.writeUnresolved(store: roaming.store, machine: machine.name))
        }
    }

    private func standing(_ roaming: MachineRoaming) throws -> RoamingStanding {
        RoamingStanding(
            roaming, record: try stores().first { $0.name == roaming.store }?.machine(roaming.roamingID),
            me: try keys().deviceID.hexText)
    }

    public func kept(_ machine: MachineConfiguration) async -> RoamingMachineStatus? {
        guard let roaming = machine.roaming, let keys = try? keys(),
            let state = try? stores().first(where: { $0.name == roaming.store })
        else { return nil }
        let record = state.machine(roaming.roamingID) ?? RoamingMachineState(roamingID: roaming.roamingID)
        let mac = record.pointer?.mac
        let names = try? chains.chain(of: state.rosters, store: state.name).newest.names(
            kid: keys.recipient.kid, key: keys.agreementKey)
        return RoamingMachineStatus(
            store: roaming.store, roamingID: roaming.roamingID, machine: machine.name,
            place: Self.place(roaming, record: record, me: keys), mac: mac,
            macName: mac.flatMap { names?[$0] }, sequence: record.pointer?.sequence,
            checkpointAt: record.pointer?.checkpointAt)
    }

    public func serviceStatus() async -> RoamingServiceStatus {
        RoamingServiceStatus(
            checkpointsAtShutdown: settings?.checkpointsAtShutdown ?? false, stores: (try? stores().count) ?? 0)
    }

    private func readPointer(of roaming: MachineRoaming, name: String) async throws {
        var context = try await context(roaming.store, roamingID: roaming.roamingID, name: name)
        _ = try await readPointer(&context)
    }

    public nonisolated func note(_ event: VirtualMachineEvent) {
        if case .state = event.kind {
            stateIncoming.yield(event)
        }
    }

    public func followRuns() async {
        for await event in stateEvents {
            guard case .state(let state, let detail) = event.kind else { continue }
            let before = runStates.updateValue(state, forKey: event.machine)
            if state.isFinal {
                runReads.removeValue(forKey: event.machine)?.cancel()
            } else if runReads[event.machine] == nil, let roaming = await roamingHere(event.name) {
                let name = event.name
                runReads[event.machine] = Task { await self.readWhileRunning(roaming, name: name) }
            }
            guard state == .stopped, detail == nil, let before, !before.isFinal,
                settings?.checkpointsAtShutdown == true, await roamingHere(event.name) != nil
            else { continue }
            let name = event.name
            Task {
                do {
                    _ = try await self.roaming(.checkpoint(machine: name)) { _ in }
                } catch {
                    self.log("\(name)'s checkpoint at shutdown failed: \(error)")
                }
            }
        }
    }

    private func roamingHere(_ name: String) async -> MachineRoaming? {
        guard let bundle = try? await bundles?.machine(named: name), let roaming = bundle.configuration.roaming,
            let standing = try? standing(roaming)
        else { return nil }
        switch standing {
        case .here: return roaming
        case .enabling, .parking, .arriving, .parked, .fork: return nil
        }
    }

    // A read that finds another Mac named makes this copy a fork, which status shows and no checkpoint or start takes.
    private func readWhileRunning(_ roaming: MachineRoaming, name: String) async {
        while true {
            do {
                try await clock.sleep(until: clock.now + Self.runningRead)
            } catch {
                return
            }
            // Another machine's work only delays the read; this one's own may be its park or move.
            guard machineRequests[name] == nil, machineRequests[roaming.roamingID] == nil else { continue }
            do {
                try await onMachineTail { try await self.readPointer(of: roaming, name: name) }
            } catch {
                log("\(name)'s pointer wasn't read while it runs: \(error)")
                continue
            }
            if (try? standing(roaming)) == .fork {
                log("\(name) moved to another Mac while it runs here: this copy is a fork.")
            }
        }
    }
}
