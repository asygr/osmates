import Foundation
import OSMatesDomain
import Synchronization

// What an osmatesd whose bundle was replaced still does (ADR-0093 point 5): nothing that launches a process or takes a
// file from the bundle, and, once a drain began, no new job and no automatic snapshot.
public final class UpdateGate: Sendable {
    private struct State {
        var isOutdated = false
        var isDraining = false
        var holders: (@Sendable () async -> UpdateHolders)?
    }

    private let state = Mutex(State())
    private let check: @Sendable () async -> Bool

    // `check` is true once the bundle was replaced, which stays so.
    public init(check: @escaping @Sendable () async -> Bool = { false }) {
        self.check = check
    }

    // The refusals name what the supervisor and the queue that take this gate run.
    public func nameHolders(running supervisor: VirtualMachineSupervisor, jobs: JobQueue) {
        state.withLock { state in
            state.holders = {
                .running(machines: await supervisor.runningNames(), jobs: await jobs.runningJobs().count)
            }
        }
    }

    public func isOutdated() async -> Bool {
        guard !state.withLock({ $0.isOutdated }) else { return true }
        guard await check() else { return false }
        state.withLock { $0.isOutdated = true }
        return true
    }

    public var isDraining: Bool { state.withLock { $0.isDraining } }

    public func startDraining() {
        state.withLock { $0.isDraining = true }
    }

    // Before any side effect of a start, a resume, a revert that boots, a throwaway run, an installation, a disk
    // image's unpacking or inspection, the newest restore image and a clone's seed.
    public func allowLaunch() async throws {
        guard await isOutdated() || isDraining else { return }
        throw ServiceError.updatePending(await holders())
    }

    // New jobs go on until a drain begins, those that launch nothing included.
    public func allowJob() async throws {
        guard isDraining else { return }
        throw ServiceError.updatePending(await holders())
    }

    public var allowsAutomaticSnapshots: Bool { !isDraining }

    private func holders() async -> UpdateHolders {
        guard let holders = state.withLock({ $0.holders }) else { return .unnamed }
        return await holders()
    }
}
