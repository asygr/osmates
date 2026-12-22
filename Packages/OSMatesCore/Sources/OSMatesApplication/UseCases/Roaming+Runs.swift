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
    // A run on the engine marks the chunks it changes, unless this build's marks missed one of the machine's.
    public func noteRun(of machine: MachineConfiguration, marksChanges: Bool) async throws -> DiskChanges? {
        var marks = marksChanges
        if let roaming = machine.roaming {
            try refuseElsewhere(machine)
            try refuseUnresolved(machine, roaming)
            let record = try stores().first { $0.name == roaming.store }?.machine(roaming.roamingID)
            marks = marks && record?.marksMissed != build
        }
        return try await bundles?.noteRun(machine.id, marking: marks ? chunkSize : nil)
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

    // Only a parked copy whose pointer a read finds gone: no Mac takes the machine back then, so its disks are lost but
    // for this copy (ADR-0260 point 6).
    public func allowSalvage(of machine: MachineConfiguration) async throws {
        guard let roaming = machine.roaming, !holding.contains(roaming.roamingID), try standing(roaming) == .parked
        else {
            try refuseElsewhere(machine)
            throw ServiceError.roaming(.parked(machine: machine.name))
        }
        let name = machine.name
        guard try await onMachineTail({ try await self.isPointerGone(roaming, name: name) }) else {
            throw ServiceError.roaming(.parked(machine: name))
        }
    }

    private func isPointerGone(_ roaming: MachineRoaming, name: String) async throws -> Bool {
        var context = try await context(roaming.store, roamingID: roaming.roamingID, name: name)
        if case .missing = try await readPointer(&context, settling: false) { return true }
        return false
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
        let read = readProblems[roaming.roamingID]
        // The pointer this Mac kept, unless a read found it gone from the store (ADR-0260 point 6).
        let isMissing = read?.place == .missing
        let pointer = isMissing ? nil : record.pointer
        let mac = pointer?.mac
        let names = try? chains.chain(of: state.rosters, store: state.name).newest.names(
            kid: keys.recipient.kid, key: keys.agreementKey)
        // A first checkpoint that stopped, or a write with no answer, holds the machine's start: osmatesd knows it
        // without a read.
        let standing = RoamingStanding(roaming, record: record, me: keys.deviceID.hexText)
        let stopped = stopped(standing, record, store: roaming.store, name: machine.name)
        return RoamingMachineStatus(
            store: roaming.store, roamingID: roaming.roamingID, machine: machine.name,
            place: isMissing ? .missing : Self.place(roaming, record: record, me: keys), mac: mac,
            macName: mac.flatMap { names?[$0] }, sequence: pointer?.sequence,
            checkpointAt: pointer?.checkpointAt,
            problem: read?.problem ?? stopped,
            unverified: read?.unverified)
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

    public func followRuns(jobs: any JobService) async {
        for await event in stateEvents {
            guard case .state(let state, let detail) = event.kind else { continue }
            let before = runStates.updateValue(state, forKey: event.machine)
            let name = event.name
            let machine = event.machine
            if state.isFinal {
                runReads.removeValue(forKey: machine)?.cancel()
            } else if runReads[machine] == nil, let roaming = await roamingHere(name) {
                runReads[machine] = Task { await self.readWhileRunning(roaming, name: name, machine: machine) }
            }
            // A fork's notice came from the read that found it, and its checkpoint would only fail.
            guard state == .stopped, detail == nil, let before, !before.isFinal,
                settings?.checkpointsAtShutdown == true, let roaming = await roamingHere(name),
                (try? standing(roaming)) != .fork
            else { continue }
            Task { await self.checkpointAtShutdown(name, machine: machine, jobs: jobs) }
        }
    }

    // A job, which the library shows as it shows one the person started; a failure is a notice, a cancel none
    // (ADR-0260 point 9).
    private func checkpointAtShutdown(_ name: String, machine: VirtualMachineID, jobs: any JobService) async {
        let failure: Explanation
        do {
            var status = try await jobs.startJob(.roam(.checkpoint(machine: name)), media: nil)
            while !status.state.isFinal {
                status = try await jobs.job(status.id, waiting: JobQueue.maximumWait)
            }
            guard status.state == .failed else { return }
            failure = status.failure?.explanation ?? Explanation(problem: "\(name)'s checkpoint failed.")
        } catch {
            failure = Explanation(error)
        }
        log("\(name)'s checkpoint at shutdown failed: \(failure)")
        await bundles?.note(.roamingCheckpointFailed(failure), of: machine)
    }

    // The Mac the kept pointer names, where this Mac opens its name.
    private func macName(_ roaming: MachineRoaming) -> String? {
        guard let keys = try? keys(), let state = try? stores().first(where: { $0.name == roaming.store }),
            let mac = state.machine(roaming.roamingID)?.pointer?.mac
        else { return nil }
        let names = try? chains.chain(of: state.rosters, store: state.name).newest.names(
            kid: keys.recipient.kid, key: keys.agreementKey)
        return names?[mac]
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

    // A read that finds another Mac named makes this copy a fork, which status shows, a notice tells, and no checkpoint
    // or start takes (ADR-0260 point 11).
    private func readWhileRunning(_ roaming: MachineRoaming, name: String, machine: VirtualMachineID) async {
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
                await bundles?.note(.roamingMovedAway(to: macName(roaming)), of: machine)
                return
            }
        }
    }
}
