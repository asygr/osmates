import Foundation
import OSMatesDomain
import OSMatesExpectations
import OSMatesTesting
import Testing

@testable import OSMatesApplication

// Android turns what it draws, and the machine's display setting stays (ADR-0296).
extension VirtualMachineRunnerTests {
    @Test(.timeLimit(.minutes(1))) func aTurnedScreenIsNoNewDisplay() async throws {
        let (runner, machine, run, coordinator) = try await shareMachine(system: .android)
        try await eventually { await runner.agentStatus().guest != nil }
        try await eventually { machine.screenTurns == [.none] }
        let turned = DisplaySpec(width: 2400, height: 1080)
        let reports = await runner.reports()
        machine.emit(.displayChanged(turned))
        for await report in reports where report.display == turned { break }
        machine.finish(with: .stopped)
        await run.value
        #expect(!coordinator.events.contains { if case .displayChanged = $0 { true } else { false } })
    }

    @Test(.timeLimit(.minutes(1))) func anotherGuestIsNotAskedForATurn() async throws {
        let (runner, machine, run, _) = try await shareMachine(system: .windows)
        try await eventually { await runner.agentStatus().guest != nil }
        machine.finish(with: .stopped)
        await run.value
        #expect(machine.screenTurns.isEmpty)
    }
}
