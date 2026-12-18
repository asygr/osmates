import Foundation
import OSMatesApplication
import OSMatesDomain
import OSMatesTesting
import Testing

// osmatesd keeps each TPM's key and hands it to the machine's worker alone, in a reply of its own (ADR-0260 point 16).
@Suite(.timeLimit(.minutes(1))) struct VirtualMachineSupervisorTPMKeyTests {
    let world = UpdateWorld()

    func windows(sealed: Bool = false) async throws -> MachineConfiguration {
        var machine = MachineConfiguration(
            name: "win", operatingSystem: .windows, cpuCount: 4, memorySize: 8 << 30, diskSize: 64 << 30,
            network: .nat(macAddress: MACAddress.randomLocallyAdministered()), account: GuestAccount(user: "me"),
            lastBuild: FakeInstalledApp.a, windowsDrivers: .setup())
        if sealed {
            machine.sealedTPM = true
        }
        try await world.store.update(machine)
        return machine
    }

    @Test func onlyTheMachinesWorkerGetsItsKey() async throws {
        let machine = try await windows()
        _ = try await world.supervisor.startMachine(named: "win")
        _ = try await world.supervisor.checkIn(machine.id, worker: 8, control: FakeMachineControl())

        let key = try await world.supervisor.tpmKey(worker: 8, for: machine.id)

        let json = try #require(await world.store.keyProtector(in: world.store.bundle(for: machine.id)))
        #expect(try KeyProtector(json: json).machine == machine.id)
        #expect(key.count == 32)
        #expect(try await world.supervisor.tpmKey(worker: 8, for: machine.id) == key)
        await #expect(throws: ServiceError.unknownMachine(machine.id)) {
            try await world.supervisor.tpmKey(worker: 4242, for: machine.id)
        }
    }

    // Before anything starts, so the start fails as asked.
    @Test func aStartWithoutItsStateFails() async throws {
        _ = try await windows(sealed: true)

        await #expect(throws: ServiceError.tpmStateMissing(machine: "win")) {
            _ = try await world.supervisor.startMachine(named: "win")
        }
        #expect(world.launcher.launched.isEmpty)
    }
}
