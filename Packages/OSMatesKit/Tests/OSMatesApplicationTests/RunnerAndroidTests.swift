import Foundation
import OSMatesDomain
import OSMatesExpectations
import OSMatesTesting
import Testing

@testable import OSMatesApplication

@Suite(.timeLimit(.minutes(1))) struct RunnerAndroidTests {
    // adbd has the image's build, which is never the app's, and stays as it is.
    @Test func servesAndroidsOwnChannelWithoutAnUpdate() async throws {
        var spec = Fixtures.spec()
        spec.guestSystem = .android
        let world = RunnerWorld(spec: spec)
        let (machine, run) = try await world.run { guest in
            guest.identity = FakeGuestAgent.identity(FakeGuestAgent.build(0x01), system: .android)
        }
        _ = try await world.runner.guest(.info)
        #expect(machine.guest.sentPackages.isEmpty)
        #expect(!world.coordinator.events.contains { if case .agentUpdating = $0 { true } else { false } })
        machine.finish(with: .stopped)
        await run.value
    }

    @Test func androidTakesForwardsAndTheWatchdogButNoShares() throws {
        var spec = Fixtures.spec()
        spec.guestSystem = .android
        try MachineSettingChange.forward(PortForward(hostPort: 8080, guestPort: 80)).validate(for: spec)
        try MachineSettingChange.watchdog(true).validate(for: spec)
        #expect(throws: NoGuestAgentError.shares) {
            try MachineSettingChange.share(SharedFolder(name: "src", folder: URL(filePath: "/tmp"))).validate(
                for: spec)
        }
    }
}
