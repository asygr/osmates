import Foundation
import OSMatesApplication
import OSMatesDomain
import OSMatesExpectations
import OSMatesTesting
import Testing

// osmatesd starts a VPN Compatible machine's network helper, for its worker alone and no longer than it (ADR-0300).
@Suite(.timeLimit(.minutes(1))) struct SupervisorNetworkHelperTests {
    let launcher = FakeWorkerLauncher()
    let helpers = FakeNetworkHelperLauncher()

    func running(on network: NetworkChoice) async throws -> (
        supervisor: VirtualMachineSupervisor, machine: MachineConfiguration, worker: Int32
    ) {
        let supervisor = VirtualMachineSupervisor(
            networks: FakeNetworkProvider(), launcher: launcher, library: .fake(store: FakeMachineStore()),
            hostNetwork: FakeHostNetwork(), processes: FakeProcessMonitor(running: []), processIdentifier: 100,
            version: "1.0", networkHelpers: helpers)
        let machine = try await supervisor.createMachine(
            MachineRequest(name: "dev", image: "debian-13", cpuCount: 2, memorySize: 2 << 30, diskSize: 8 << 30))
        _ = try await supervisor.change(.network(network), of: "dev")
        _ = try await supervisor.startMachine(named: "dev")
        let worker = launcher.nextWorker
        _ = try await supervisor.checkIn(machine.id, worker: worker, control: FakeMachineControl())
        return (supervisor, machine, worker)
    }

    @Test func startsOneForTheMachinesAddressAndEndsItWithItsWorker() async throws {
        let (supervisor, machine, worker) = try await running(on: .vpnCompatible)
        let first = try await supervisor.startNetworkHelper(worker: worker, for: machine.id)
        let second = try await supervisor.startNetworkHelper(worker: worker, for: machine.id)
        #expect(try helpers.guests == Array(repeating: #require(machine.network?.macAddress), count: 2))
        #expect(helpers.ended.isEmpty)
        launcher.exit(worker)
        try await eventually { helpers.ended.count == 2 }
        #expect(Set(helpers.ended) == [first.process, second.process])
    }

    @Test func startsNoneForAnyoneElseOrOnAnotherNetwork() async throws {
        let (supervisor, machine, worker) = try await running(on: .vpnCompatible)
        await #expect(throws: ServiceError.unknownMachine(machine.id)) {
            try await supervisor.startNetworkHelper(worker: worker + 1, for: machine.id)
        }
        let (other, natted, itsWorker) = try await running(on: .nat)
        await #expect(throws: ServiceError.unknownMachine(natted.id)) {
            try await other.startNetworkHelper(worker: itsWorker, for: natted.id)
        }
        #expect(helpers.guests.isEmpty)
    }
}
