import Foundation
import Network
import OSMatesDomain

private typealias HostIP = OSMatesDomain.IPAddress

extension DevicePeer {
    // What Network.framework knows of an accepted connection before it starts, so before any TLS.
    init?(_ connection: NWConnection) {
        guard case .hostPort(let host, _) = connection.endpoint else { return nil }
        let (remote, scope) = Self.address(of: host)
        guard let remote else { return nil }
        let path = connection.currentPath
        var local: HostIP?
        if case .hostPort(let localHost, _)? = path?.localEndpoint {
            local = Self.address(of: localHost).address
        }
        self.init(
            remote: remote, remoteScope: scope, local: local, interface: path?.availableInterfaces.first?.name)
    }

    private static func address(of host: NWEndpoint.Host) -> (address: HostIP?, scope: String?) {
        switch host {
        case .ipv4(let address):
            return (HostIP(String(describing: address)), nil)
        case .ipv6(let address):
            var text = String(describing: address)
            if let percent = text.firstIndex(of: "%") {
                text = String(text[..<percent])
            }
            return (HostIP(text), address.interface?.name)
        case .name:
            return (nil, nil)
        @unknown default:
            return (nil, nil)
        }
    }
}
