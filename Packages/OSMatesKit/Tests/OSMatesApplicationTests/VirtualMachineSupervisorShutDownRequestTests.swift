import Foundation
import OSMatesApplication
import OSMatesDomain
import OSMatesExpectations
import OSMatesTesting
import Testing

// A person's Shut Down through osmatesd: the worker asks the guest, and nothing turns the machine off (ADR-0271).
extension VirtualMachineSupervisorTests {
    @Test func aPersonsShutDownLeavesAGuestThatDeclinesOn() async throws {
        let supervisor = makeSupervisor()
        let machine = try await createMachine(in: supervisor)
        _ = try await runMachine(machine, in: supervisor)
        try await supervisor.answersShutDown(machine.id, by: control, launcher: launcher, declines: true)

        _ = try await supervisor.requestShutDown(machine.id)
        try await eventually {
            try await supervisor.info(of: "dev").status.shutDownRequest == .unanswered
        }

        #expect(try await supervisor.info(of: "dev").status.state == .running)
        #expect(control.stopCount == 0 && control.powerOffCount == 0)
        #expect(launcher.terminated.isEmpty && launcher.forceTerminated.isEmpty)
        try await supervisor.report(.running, detail: nil, for: machine.id)
        #expect(try await supervisor.info(of: "dev").status.shutDownRequest == nil)
    }

    @Test func aPersonsShutDownEndsTheMachineOnceItsGuestDoes() async throws {
        let supervisor = makeSupervisor()
        let machine = try await createMachine(in: supervisor)
        _ = try await runMachine(machine, in: supervisor)
        try await supervisor.answersShutDown(machine.id, by: control, launcher: launcher, declines: false)

        _ = try await supervisor.requestShutDown(machine.id)
        try await eventually { try await supervisor.info(of: "dev").status.state == .stopped }

        #expect(try await supervisor.info(of: "dev").status.shutDownRequest == nil)
        #expect(control.shutDownRequestCount == 1 && control.stopCount == 0)
    }

    // The percent shows while the machine still runs, as in its window (ADR-0060).
    @Test func windowsUpdatesShowWhileAPersonsShutDownWaits() async throws {
        let supervisor = makeSupervisor()
        let machine = try await createMachine(in: supervisor)
        _ = try await runMachine(machine, in: supervisor)
        let wait = ShutdownWait(work: .installingUpdates, percent: 19, since: .now)

        try await supervisor.report(
            .running, detail: nil, shutdownWait: wait, shutDownRequest: .asked, for: machine.id)
        #expect(try await supervisor.info(of: "dev").status.shutdownWait == wait)
        try await supervisor.report(.running, detail: nil, shutDownRequest: .unanswered, for: machine.id)

        #expect(try await supervisor.info(of: "dev").status.shutdownWait == nil)
    }

    // Its worker refuses the request, and Force Stop is left.
    @Test func aPersonsShutDownNeverCutsAMachineAFullVolumeHolds() async throws {
        let supervisor = makeSupervisor()
        let machine = try await createMachine(in: supervisor)
        _ = try await runMachine(machine, in: supervisor)
        let full = PauseReason.volumeFull(path: "/m/disk.img")
        try await supervisor.report(.paused, detail: full.description, pauseReason: full, for: machine.id)
        let refusal = ServiceError.machinePaused("dev", full.description, reason: full)
        control.onRequestShutDown = { throw refusal }

        await #expect(throws: refusal) { _ = try await supervisor.requestShutDown(machine.id) }

        #expect(try await supervisor.info(of: "dev").status.state == .paused)
        #expect(control.stopCount == 0 && control.powerOffCount == 0)
    }

    @Test func aPersonsShutDownKeepsASuspendedMachinesMemory() async throws {
        let supervisor = makeSupervisor()
        let machine = try await suspended(supervisor)

        await #expect(throws: ServiceError.self) { _ = try await supervisor.requestShutDown(machine.id) }

        #expect(await store.suspensions[machine.id] == Self.suspension)
        #expect(await store.discardedSuspensions.isEmpty)
    }

    @Test func aPersonsShutDownJoinsAStop() async throws {
        let supervisor = makeSupervisor()
        let machine = try await createMachine(in: supervisor)
        _ = try await runMachine(machine, in: supervisor)
        try await supervisor.stop(machine.id)

        _ = try await supervisor.requestShutDown(machine.id)

        #expect(control.stopCount == 1 && control.shutDownRequestCount == 0)
    }
}
