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
