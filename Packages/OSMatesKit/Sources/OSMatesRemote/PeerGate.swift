import NIOCore
import NIOTransportServices
import OSMatesDomain
import OSMatesPlatform

// Decides on an accepted connection while it is unstarted, so before any TLS (ADR-0151 point 2).
final class PeerGate: Sendable {
    private let machineNetworks: Shared<[IPRange]>
    private let admits: @Sendable (DevicePeer, DevicePeerFilter) -> Bool

    init(machineNetworks: [IPRange], admits: @escaping @Sendable (DevicePeer, DevicePeerFilter) -> Bool) {
        self.machineNetworks = Shared(machineNetworks)
        self.admits = admits
    }

    func update(machineNetworks: [IPRange]) {
        self.machineNetworks.withLock { $0 = machineNetworks }
    }

    // Nil when the connection may not go on.
    func peer(of channel: any Channel) -> DevicePeer? {
        guard let connection = try? channel.syncOptions?.getOption(NIOTSChannelOptions.connection),
            let peer = DevicePeer(connection)
        else { return nil }
        let filter = DevicePeerFilter.make(
            machineRanges: machineNetworks.withLock { $0 }, hostRanges: HostInterfaces.ranges(),
            services: HostInterfaces.services())
        return admits(peer, filter) ? peer : nil
    }
}
