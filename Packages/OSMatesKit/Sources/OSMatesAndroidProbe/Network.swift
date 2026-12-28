import Foundation
import OSMatesDomain
import OSMatesEgress
import OSMatesHypervisor
import OSMatesPlatform
import OSMatesVmnet

// The network as a worker binds it (OSMatesWorker/NetworkBinder.swift): vmnet behind the machine's filter.
final class ProbeNetwork: Sendable {
    static let macAddress = MACAddress("02:4f:53:4d:41:01") ?? .randomLocallyAdministered()

    let link: HypervisorEngine.NetworkLink
    private let filter: EgressFilter
    private let addresses: HostAddressMonitor
    private let network: VmnetNetwork

    init(mode: NetworkSpec.Mode, machine: VirtualMachineID, closing ports: Set<UInt16>) async throws {
        let filter = EgressFilter(machine: machine, resolver: SystemNameResolver(), routeMTU: SystemRouteMTU())
        filter.close(ports: ports)
        filter.apply(.open)
        let addresses = HostAddressMonitor { print("network: \($0)") }
        let network = try await VmnetCalls.process.network(NetworkSpec(name: "android-probe", mode: mode))
        let interface = try await VmnetCalls.process.interface(on: network, offloads: .checksumAndSegmentation)
        let read = try addresses.snapshot()
        let host = network.hostAddresses(in: read.interfaces)
        let made = filter.port(
            network: EgressFilter.Network(
                guestMAC: Self.macAddress, gateway: host.ipv4, subnet: network.subnet, gatewayIPv6: host.ipv6,
                ipv6Prefix: network.ipv6Prefix, mode: mode, hostRead: read, identity: network),
            upstream: FrameLink(
                maximumFrameSize: interface.maximumFrameSize, write: interface.write, read: interface.read(into:),
                onReadable: interface.onReadable, stop: interface.stop))
        made.activate()
        let port = made.link
        link = HypervisorEngine.NetworkLink(
            maximumFrameSize: port.maximumFrameSize, write: port.write, read: port.read, onReadable: port.onReadable,
            stop: port.stop)
        self.filter = filter
        self.addresses = addresses
        self.network = network
        print(
            "network: \(mode.label), the Mac at \(host.ipv4) and \(host.ipv6.map(String.init(describing:)) ?? "no IPv6 address")"
        )
    }

    var status: String {
        let status = filter.status()
        return "network: \(status.allowed) flows allowed, \(status.refused) refused"
    }

    func stop() {
        link.stop()
        filter.stop()
    }
}
