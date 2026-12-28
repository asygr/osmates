import Foundation
import OSMatesDomain
import OSMatesExpectations
import OSMatesTesting
import Testing

@testable import OSMatesApplication

@Suite(.timeLimit(.minutes(1))) struct RunnerAndroidTests {
    // adbd has the image's build, which is never the app's, and stays as it is. It takes no notice.
    @Test func servesAndroidsOwnChannelWithoutAnUpdate() async throws {
        var spec = Fixtures.spec()
        spec.guestSystem = .android
        let world = RunnerWorld(spec: spec)
        let (machine, run) = try await world.run { guest in
            guest.identity = FakeGuestAgent.identity(FakeGuestAgent.build(0x01), system: .android)
        }
        _ = try await world.runner.guest(.info)
        #expect(machine.guest.sentPackages.isEmpty)
        #expect(machine.guest.hostCalls.notices.isEmpty)
        #expect(!world.coordinator.events.contains { if case .agentUpdating = $0 { true } else { false } })
        machine.finish(with: .stopped)
        await run.value
    }

    // Android does nothing with the power button.
    @Test func shutDownAsksAndroidItself() async throws {
        var spec = Fixtures.spec()
        spec.guestSystem = .android
        let world = RunnerWorld(spec: spec)
        let (machine, run) = try await world.run { $0.identity = FakeGuestAgent.identity(system: .android) }
        _ = try await world.runner.guest(.info)
        try await world.runner.requestShutDown()
        #expect(machine.guest.powerOffs == 1 && machine.stopRequests == 0)
        machine.finish(with: .stopped)
        await run.value
    }

    @Test(arguments: [true, false]) func aShutDownDuringTheStartWaitsForAdbd(isStop: Bool) async throws {
        var spec = Fixtures.spec()
        spec.guestSystem = .android
        let world = RunnerWorld(spec: spec) { $0.shutDownRequestShown = .seconds(30) }
        let (machine, run) = try await world.run { guest in
            guest.identity = FakeGuestAgent.identity(system: .android)
            guest.isReachable = false
        }
        if isStop { await world.runner.stop() } else { try await world.runner.requestShutDown() }
        try await Task.sleep(for: .milliseconds(150))
        #expect(machine.guest.powerOffs == 0 && machine.stopRequests == 0)
        machine.guest.isReachable = true
        try await eventually { machine.guest.powerOffs == 1 }
        #expect(machine.stopRequests == 0)
        machine.finish(with: .stopped)
        await run.value
    }

    // adbd answers while surfaceflinger restarts for ever, so the session never has a user.
    @Test func aStartThatDoesNotFinishIsSaidUntilItDoes() async throws {
        var spec = Fixtures.spec()
        spec.guestSystem = .android
        spec.snapshotBeforeUpdate = "Before Android 17, build 2"
        let clock = ManualClock()
        let world = RunnerWorld(spec: spec, clock: clock) { $0.androidStartShown = .seconds(2) }
        let starting = GuestSessionState(isGraphical: true)
        let (machine, run) = try await world.run { $0.session = starting }
        var updated = UnfinishedStart(snapshotBeforeUpdate: "Before Android 17, build 2")

        // A guest that restarts over and over is still in its first start.
        try await drive(clock) { machine.guest.answered.filter { $0 == "session/state" }.count > 20 }
        #expect(world.details.isEmpty)
        machine.emit(.restarted(lastScreen: nil))
        try await drive(clock) { world.coordinator.reports.last?.detail == updated.description }
        #expect(await unfinishedStart(world) == updated)

        machine.guest.signIn("Owner")
        try await drive(clock) { world.coordinator.reports.count > 2 && world.coordinator.reports.last?.detail == nil }
        #expect(await unfinishedStart(world) == nil)

        // The update has started once, so a later start that hangs isn't laid at its door.
        let reports = world.coordinator.reports.count
        machine.guest.session = starting
        machine.emit(.restarted(lastScreen: nil))
        updated.snapshotBeforeUpdate = nil
        try await drive(clock) { world.coordinator.reports.last?.detail == updated.description }
        #expect(world.coordinator.reports.count == reports + 1)
        machine.finish(with: .stopped)
        await run.value
    }

    private func unfinishedStart(_ world: RunnerWorld) async -> UnfinishedStart? {
        var reports = await world.runner.reports().makeAsyncIterator()
        return await reports.next()?.unfinishedStart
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
