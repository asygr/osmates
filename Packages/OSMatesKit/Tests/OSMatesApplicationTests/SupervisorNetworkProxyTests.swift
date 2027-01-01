import Foundation
import OSMatesDomain
import OSMatesTesting
import Testing

@testable import OSMatesApplication

// The password of a machine's proxy: in the Keychain for as long as config.json names its username, and given to the
// network helper alone (ADR-0301).
@Suite(.timeLimit(.minutes(1))) struct SupervisorNetworkProxyTests {
    static let proxy = NetworkProxy(kind: .socks5, host: "proxy.example.com", port: 1080, username: "ana")
    static let secret = "pw-7f3a"

    let secrets = FakeSecretStore()
    let store = FakeMachineStore()
    let launcher = FakeWorkerLauncher()
    let helpers = FakeNetworkHelperLauncher()
    let library: MachineLibrary
    let supervisor: VirtualMachineSupervisor

    init() {
        library = .fake(store: store, secrets: secrets)
        supervisor = VirtualMachineSupervisor(
            networks: FakeNetworkProvider(), launcher: launcher, library: library, hostNetwork: FakeHostNetwork(),
            processes: FakeProcessMonitor(running: []), processIdentifier: 100, version: "1.0",
            networkHelpers: helpers)
    }

    private func proxied() async throws -> MachineConfiguration {
        var request = MachineRequest(
            name: "dev", image: "debian-13", cpuCount: 2, memorySize: 2 << 30, diskSize: 8 << 30)
        request.network = .vpnCompatible
        request.proxy = Self.proxy
        request.proxyPassword = Self.secret
        return try await supervisor.createMachine(request)
    }

    private func item(_ machine: MachineConfiguration) -> String { "\(machine.id).proxy-password" }

    private func startHelper(of machine: MachineConfiguration) async throws {
        _ = try await supervisor.startMachine(named: machine.name)
        let worker = launcher.nextWorker
        _ = try await supervisor.checkIn(machine.id, worker: worker, control: FakeMachineControl())
        _ = try await supervisor.startNetworkHelper(worker: worker, for: machine.id)
    }

    @Test func theHelperAloneGetsThePassword() async throws {
        let machine = try await proxied()
        #expect(machine.network?.proxy == Self.proxy)
        #expect(!String(decoding: try JSONEncoder().encode(machine), as: UTF8.self).contains(Self.secret))
        #expect(try secrets.secret(for: item(machine)) == Self.secret)
        try await startHelper(of: machine)
        #expect(helpers.proxies == [ProxyAccess(proxy: Self.proxy, password: Self.secret)])
        #expect(!"\(helpers.proxies)".contains(Self.secret))
    }

    // Never a helper that would go out another way.
    @Test func startsNoHelperWithoutThePassword() async throws {
        let machine = try await proxied()
        try secrets.removeSecret(for: item(machine))
        await #expect(
            throws: ServiceError.invalidSpecification(.networkProxy(.passwordGone(machine: "dev")))
        ) { try await startHelper(of: machine) }
        #expect(helpers.guests.isEmpty)
    }

    @Test func keepsThePasswordOfTheSameUsername() async throws {
        let machine = try await proxied()
        var moved = Self.proxy
        moved.port = 1081
        _ = try await supervisor.change(.proxy(moved), of: "dev")
        #expect(try secrets.secret(for: item(machine)) == Self.secret)
        var other = Self.proxy
        other.username = "ben"
        await #expect(throws: ServiceError.settingOutOfRange(.networkProxy(.needsPassword(username: "ben")))) {
            try await supervisor.change(.proxy(other), of: "dev")
        }
        #expect(try await library.machine(named: "dev").network?.proxy == moved)
        _ = try await supervisor.change(.proxy(other, password: "new"), of: "dev")
        #expect(try secrets.secret(for: item(machine)) == "new")
    }

    @Test(arguments: [MachineSettingChange.proxy(nil), .network(.nat)])
    func forgetsThePasswordWithTheProxy(_ change: MachineSettingChange) async throws {
        let machine = try await proxied()
        _ = try await supervisor.change(change, of: "dev")
        #expect(try secrets.secret(for: item(machine)) == nil)
        #expect(try await library.machine(named: "dev").network?.proxy == nil)
    }

    @Test func aCloneGoesThroughTheProxyAndADeleteTakesItsPassword() async throws {
        _ = try await proxied()
        _ = try await supervisor.cloneMachine(CloneRequest(source: "dev", name: "copy"))
        let clone = try await library.machine(named: "copy")
        #expect(clone.network?.proxy == Self.proxy)
        #expect(try secrets.secret(for: item(clone)) == Self.secret)
        try await supervisor.deleteMachine(named: "copy")
        #expect(try secrets.secret(for: item(clone)) == nil)
    }

    @Test func aRunningMachineKeepsItsProxy() async throws {
        let machine = try await proxied()
        try await startHelper(of: machine)
        try await supervisor.report(.running, detail: nil, for: machine.id)
        await #expect(throws: ServiceError.self) { try await supervisor.change(.proxy(nil), of: "dev") }
        #expect(try await library.machine(named: "dev").network?.proxy == Self.proxy)
    }

    // The Mac's name servers are not the guest's to see.
    @Test func itsSeedNamesNoNameServer() async throws {
        let network = FakeHostNetwork([IPv4Address(0x0808_0808)])
        let library = MachineLibrary.fake(secrets: secrets, hostNetwork: network)
        var machine = MachineConfiguration(
            name: "dev", operatingSystem: .linux, cpuCount: 2, memorySize: 2 << 30, diskSize: 8 << 30,
            network: .vpnCompatible(macAddress: .randomLocallyAdministered()), account: GuestAccount(user: "me"))
        #expect(await library.seed(for: machine, userData: nil)?.nameservers == [IPv4Address(0x0808_0808)])
        machine.network = .vpnCompatible(macAddress: .randomLocallyAdministered(), proxy: Self.proxy)
        #expect(await library.seed(for: machine, userData: nil)?.nameservers == [])
    }
}
