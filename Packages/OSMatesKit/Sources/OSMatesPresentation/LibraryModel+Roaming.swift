import Foundation
import OSMatesApplication
import OSMatesDomain

// A roaming machine's checkpoint, park and move here, which run as jobs in osmatesd and are followed as moves are, and
// where the machines of this Mac's stores are (ADR-0260 point 23).
extension LibraryModel {
    // Asked before a move here takes the machine from the Mac its pointer names, with that pointer (ADR-0260 point 11).
    public typealias ForcedMoveQuestion = @MainActor (RoamingMachineStatus) async -> Bool

    public func checkpoint(_ item: LibraryEntry) async {
        guard actions(of: item).allows(.checkpoint) else { return }
        await runRoam(.checkpoint(machine: item.name), kind: .checkpoint, of: item, failing: .checkpoint)
    }

    public func park(_ item: LibraryEntry) async {
        guard actions(of: item).allows(.park) else { return }
        await runRoam(.park(machine: item.name), kind: .park, of: item, failing: .park)
    }

    public enum MoveHereOutcome {
        case moved
        // The person said no, the job was cancelled, or osmatesd lost it.
        case stopped
        case failed(any Error)
    }

    public func moveHere(_ item: LibraryEntry, asking: ForcedMoveQuestion) async {
        guard actions(of: item).allows(.moveHere), let status = item.configuration?.roamingStatus else { return }
        if case .failed(let error) = await moveHere(status, name: nil, volume: nil, of: item.id, asking: asking) {
            report(.moveHere, machine: item.name, error: error)
        }
    }

    // A parked machine moves at once. Any other, and one whose pointer didn't verify, is read again first: one that
    // another Mac has, took from this copy, or whose pointer doesn't verify moves by force after the question, which
    // names the pointer as it is, and one this Mac has meanwhile doesn't move, its status offering Roam Again. A pointer
    // that changed between that read and the write asks once more, and a second change is the move's failure. A machine
    // whose roam job runs, from any surface, doesn't move.
    public func moveHere(
        _ status: RoamingMachineStatus, name: String?, volume: String?, of id: VirtualMachineID? = nil,
        asking: ForcedMoveQuestion
    ) async -> MoveHereOutcome {
        guard roamJob(roamingID: status.roamingID) == nil else { return .stopped }
        var known = status
        for pass in 0..<2 {
            var force: RoamingPointer.Force?
            if known.place != .parked || known.unverified != nil {
                let fresh: RoamingMachineStatus
                do {
                    guard let read = try await readRoaming(known.roamingID) else { return .stopped }
                    fresh = read
                } catch {
                    return .failed(error)
                }
                known = fresh
                if fresh.place == .thisMac || fresh.place == .enabling {
                    await refreshRoaming(now: true)
                    return .stopped
                }
                if let forced = fresh.forced {
                    guard await asking(fresh) else { return .stopped }
                    force = forced
                }
            }
            let request = RoamingRequest.moveHere(machine: known.roamingID, name: name, volume: volume, force: force)
            let started: JobStatus
            do {
                started = try await jobs.startJob(.roam(request), media: nil)
            } catch {
                return .failed(error)
            }
            let end = await followRoam(started.id, kind: .moveHere, of: id, roamingID: known.roamingID, report: nil)
                .value
            switch end?.state {
            case .succeeded: return .moved
            case .failed:
                guard let failure = end?.failure else { return .stopped }
                guard pass == 0, Self.isTakenMeanwhile(failure.explanation) else { return .failed(failure) }
                known.place = .anotherMac
            default: return .stopped
            }
        }
        return .stopped
    }

    // The machine's first checkpoint, after which it roams with this Mac as its Mac; and its way back to a machine that
    // doesn't roam, `local` leaving the store as it is. Machine Settings says the failure in place.
    public func roam(_ item: LibraryEntry, through store: String) async -> (any Error)? {
        await runFollowed(.enable(machine: item.name, store: store), kind: .enable, of: item)
    }

    public func stopRoaming(_ item: LibraryEntry, local: Bool) async -> (any Error)? {
        await runFollowed(.disable(machine: item.name, local: local), kind: .disable, of: item)
    }

    private func runFollowed(_ request: RoamingRequest, kind: LibraryEntry.RoamJob.Kind, of item: LibraryEntry) async
        -> (any Error)?
    {
        do {
            let started = try await jobs.startJob(.roam(request), media: nil)
            let end = await followRoam(started.id, kind: kind, of: item.id, roamingID: nil, report: nil).value
            return end?.state == .failed ? end?.failure : nil
        } catch {
            return error
        }
    }

    // Reads ahead the chunks a move here would fetch, for a machine another Mac has. The caller says its failure.
    public func prefetch(_ status: RoamingMachineStatus) async -> (any Error)? {
        guard roamJob(roamingID: status.roamingID) == nil else { return nil }
        do {
            let started = try await jobs.startJob(.roam(.prefetch(machine: status.roamingID)), media: nil)
            let end = await followRoam(started.id, kind: .prefetch, of: nil, roamingID: status.roamingID, report: nil)
                .value
            return end?.state == .failed ? end?.failure : nil
        } catch {
            return error
        }
    }

    public func cancelRoam(_ item: LibraryEntry) async {
        guard let roam = roams[item.id] else { return }
        do {
            try await jobs.cancelJob(roam.job)
        } catch {
            report(Self.action(of: roam.kind), machine: item.name, error: error)
        }
    }

    // A job another app started names no kind: its failure is told as the checkpoint, the job osmatesd starts itself.
    static func action(of kind: LibraryEntry.RoamJob.Kind?) -> Action {
        switch kind {
        case .enable: .roam
        case .checkpoint, nil: .checkpoint
        case .park: .park
        case .moveHere: .moveHere
        case .prefetch: .prefetch
        case .disable: .stopRoaming
        }
    }

    public func cancelArrival(_ roamingID: String) async {
        guard let arrival = arrivals[roamingID] else { return }
        do {
            try await jobs.cancelJob(arrival.job)
        } catch {
            let name = roamingMachines?.first { $0.roamingID == roamingID }?.name
            report(Self.action(of: arrival.kind), machine: name, error: error)
        }
    }

    // Where every machine of this Mac's stores is, read at most once a minute unless asked now. Reading a pointer
    // keeps it, so the listing follows; a failure keeps the last answer.
    public func refreshRoaming(now: Bool = false) async {
        guard let roaming else { return }
        if !now, let read = roamingRead, ContinuousClock.now - read < .seconds(60) { return }
        roamingRead = .now
        do {
            guard case .machines(let machines) = try await roaming.roaming(.status(machine: nil)) else { return }
            roamingMachines = machines
            roamingProblem = nil
            try? await reloadListing()
        } catch {
            roamingProblem = error
        }
    }

    // A store's recovery key another Mac chose, offered while this Mac has none of its own, but one put off here
    // (ADR-0260 point 15).
    public var storeRecoveryOffer: StoreRecoveryOffer? {
        guard let offer = status?.recoveryKey?.storeOffer, offer != putOffOffer else { return nil }
        return offer
    }

    // The roster the person was shown: osmatesd takes its key only while the newest roster still names it.
    public func useStoreRecoveryKey(_ offer: StoreRecoveryOffer) async throws -> RecoveryKeyResealing {
        guard let roaming else { throw ServiceError.roaming(.unknownStore(offer.store)) }
        let reply = try await roaming.roaming(.useRecoveryKey(store: offer.store, roster: offer.roster))
        await refreshStatus()
        guard case .rosterChanged(let change) = reply else { return RecoveryKeyResealing(resealed: 0, notResealed: []) }
        return change.resealing
    }

    // Not Now: osmatesd offers it again once a newer roster names another key. It answers after the store requests
    // before this one, so the offer's sheet doesn't wait for it.
    public func putOff(_ offer: StoreRecoveryOffer) async {
        putOffOffer = offer
        do {
            _ = try await roaming?.roaming(.dismissRecoveryOffer(store: offer.store, roster: offer.roster))
            await refreshStatus()
        } catch {
            report(.putOffStoreKey, machine: nil, error: error)
        }
    }

    // The machines a move here can bring, or a move that stopped goes on with: in a store, and not on this Mac.
    public var awayMachines: [RoamingMachineStatus] {
        (roamingMachines ?? []).filter { RoamingPlace($0).movesHere }
    }

    private func readRoaming(_ roamingID: String) async throws -> RoamingMachineStatus? {
        guard let roaming, case .machines(let machines) = try await roaming.roaming(.status(machine: roamingID)) else {
            return nil
        }
        return machines.first
    }

    // osmatesd's `onAnotherMac` offers the forced move: another Mac wrote the pointer since it was read.
    private static func isTakenMeanwhile(_ explanation: Explanation) -> Bool {
        explanation.actions.contains { if case .moveHere(_, true) = $0 { true } else { false } }
    }

    private func runRoam(
        _ request: RoamingRequest, kind: LibraryEntry.RoamJob.Kind, of item: LibraryEntry, failing action: Action
    ) async {
        do {
            let started = try await jobs.startJob(.roam(request), media: nil)
            _ = await followRoam(started.id, kind: kind, of: item.id, roamingID: nil, report: action).value
        } catch {
            report(action, machine: item.name, error: error)
        }
    }

    // A job the listing names is followed once, whoever started it; only one started here reports its failure.
    @discardableResult
    func followRoam(
        _ job: JobID, kind: LibraryEntry.RoamJob.Kind?, of id: VirtualMachineID?, roamingID: String?,
        report action: Action?
    ) -> Task<JobStatus?, Never> {
        followedRoams.insert(job)
        setRoam(LibraryEntry.RoamJob(job: job, kind: kind), of: id, roamingID: roamingID)
        return Task {
            var status: JobStatus?
            while status?.state.isFinal != true {
                do {
                    let current = try await jobs.job(job, waiting: timing.creationPoll)
                    status = current
                    if let progress = current.progress, !current.state.isFinal {
                        let roam = LibraryEntry.RoamJob(
                            job: job, kind: kind, fraction: progress.fraction, message: progress.message.description)
                        setRoam(roam, of: id, roamingID: roamingID)
                    }
                } catch ServiceError.noSuchJob {
                    status = nil
                    break
                } catch {
                    try? await Task.sleep(for: timing.retry)
                }
            }
            for (held, roam) in roams where roam.job == job {
                setRoam(nil, of: held, roamingID: nil)
            }
            if let roamingID, arrivals[roamingID]?.job == job {
                arrivals[roamingID] = nil
            }
            if let action, let status, status.state == .failed, let failure = status.failure {
                report(action, machine: status.machine, error: failure)
            }
            await refreshRoaming(now: true)
            try? await reloadListing()
            if let selection, selection == id ?? roamingID.flatMap(machine(roamingID:)) {
                refreshSelectedInfo()
            }
            return status
        }
    }

    // The Move Here sheet names a machine by its roamingID: the library's machine of it holds the job too.
    private func setRoam(_ roam: LibraryEntry.RoamJob?, of id: VirtualMachineID?, roamingID: String?) {
        if let roamingID {
            arrivals[roamingID] = roam
        }
        guard let id = id ?? roamingID.flatMap(machine(roamingID:)) else { return }
        roams[id] = roam
        if let index = items.firstIndex(where: { $0.id == id }) {
            items[index].roam = roam
        }
    }

    // The roam job that runs for the machine, the library's or one arriving.
    public func roamJob(roamingID: String) -> LibraryEntry.RoamJob? {
        arrivals[roamingID] ?? machine(roamingID: roamingID).flatMap { roams[$0] }
    }

    private func machine(roamingID: String) -> VirtualMachineID? {
        items.first { $0.configuration?.roaming?.roamingID == roamingID }?.id
    }
}
