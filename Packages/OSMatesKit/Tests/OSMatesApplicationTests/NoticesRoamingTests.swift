import Foundation
import OSMatesDomain
import OSMatesExpectations
import OSMatesTesting
import Testing

@testable import OSMatesApplication

// A roaming machine's forced move, rollback and failed checkpoint, told on every Mac that has it (ADR-0260).
extension NoticesTests {
    @Test func aForcedMoveAndAFailedCheckpointAreTold() async throws {
        let id = VirtualMachineID()
        let (notices, running) = makeNotices()
        defer { running.cancel() }
        let failure = Explanation(problem: "The store didn’t answer.")

        note(notices, .roamingMovedAway(to: "Air"), id, "win")
        note(notices, .roamingCheckpointFailed(failure), id, "win")
        try await settle(notices)

        #expect(seen.map(\.id) == [.movedAway(id), .checkpoint(id)])
        #expect(
            seen.map(\.subject) == [
                .roamingMovedAway(machine: id, name: "win", to: "Air"),
                .roamingCheckpointFailed(machine: id, name: "win", explanation: failure),
            ])
    }

    // A job that leaves the machine here or parks it ended both; a failed one, or one that left it away, ends neither.
    @Test func aRoamJobThatLeavesTheMachineHereWithdrawsBoth() async throws {
        let id = VirtualMachineID()
        let (notices, running) = makeNotices()
        defer { running.cancel() }
        note(notices, .roamingMovedAway(to: nil), id, "win")
        note(notices, .roamingCheckpointFailed(Explanation(problem: "No store.")), id, "win")
        try await settle(notices)

        note(notices, .roamEnded(at: nil), id, "win")
        note(notices, .roamEnded(at: .anotherMac), id, "win")
        try await settle(notices)
        #expect(try await current(notices).filter(\.isWithdrawn).isEmpty)

        note(notices, .roamEnded(at: .thisMac), id, "win")
        try await settle(notices)
        #expect(Set(try await current(notices).filter(\.isWithdrawn).map(\.id)) == [.movedAway(id), .checkpoint(id)])

        let parked = VirtualMachineID()
        note(notices, .roamingCheckpointFailed(Explanation(problem: "No store.")), parked, "mac")
        try await settle(notices)
        note(notices, .roamEnded(at: .parked), parked, "mac")
        try await settle(notices)
        #expect(try await current(notices).filter { !$0.isWithdrawn }.isEmpty)
    }

    // The same rollback, refused at each read, is told once in the half hour; its answer, or another checkpoint put
    // back, is told at once.
    @Test func aRollbackRepeatsOnlyForAnotherCheckpointOrItsAnswer() async throws {
        let id = VirtualMachineID()
        let (notices, running) = makeNotices()
        defer { running.cancel() }
        func rollback(found: UInt64, answered: Bool) -> VirtualMachineEvent.Kind {
            .roamingRollback(store: "home", held: 5, found: found, answered: answered)
        }

        note(notices, rollback(found: 3, answered: false), id, "win")
        note(notices, rollback(found: 3, answered: false), id, "win")
        note(notices, rollback(found: 3, answered: true), id, "win")
        note(notices, rollback(found: 2, answered: false), id, "win")
        note(notices, rollback(found: 2, answered: false), id, "win")
        try await settle(notices)

        #expect(seen.map(\.id) == Array(repeating: .rollback(id), count: 3))
        #expect(
            seen.map(\.subject) == [
                .roamingRollback(machine: id, name: "win", store: "home", held: 5, found: 3, answered: false),
                .roamingRollback(machine: id, name: "win", store: "home", held: 5, found: 3, answered: true),
                .roamingRollback(machine: id, name: "win", store: "home", held: 5, found: 2, answered: false),
            ])
    }
}
