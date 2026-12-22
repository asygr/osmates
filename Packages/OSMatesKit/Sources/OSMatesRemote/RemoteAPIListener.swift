import Foundation
import Hummingbird
import HummingbirdCore
import NIOCore
import NIOTransportServices
import Network
import OSMatesDomain

// The remote API over HTTP/1.1 and mutual TLS (docs/remote-protocol.md, ADR-0263). It binds and accepts by itself:
// Hummingbird's own server has no place for a check before TLS.
public final class RemoteAPIListener: DeviceListening, Sendable {
    struct Limits: Sendable {
        var connections = RemoteConnections.Limits()
        var connection = RemoteConnectionHandler.Limits()
        var idle = Duration.seconds(120)
        var header = 16 * 1024
    }

    private let group: NIOTSEventLoopGroup
    private let channel: any Channel
    private let gate: PeerGate
    let connections: RemoteConnections
    public let port: Int

    public convenience init(port: UInt16, identity: DeviceIdentity, state: RemoteHelperState) async throws {
        try await self.init(port: port, identity: identity, state: state, api: RemoteAPI())
    }

    // `admits` decides before TLS.
    init(
        port: UInt16, identity: DeviceIdentity, state: RemoteHelperState, api: RemoteAPI,
        admits: @escaping @Sendable (DevicePeer, DevicePeerFilter) -> Bool = { peer, filter in filter.admits(peer) },
        limits: Limits = Limits(), now: @escaping @Sendable () -> Date = { .now }
    ) async throws {
        let gate = PeerGate(machineNetworks: state.machineNetworks, admits: admits)
        let connections = RemoteConnections(RemoteAdmission(state), limits: limits.connections, now: now)
        let parameters = NWParameters(
            tls: DeviceTLS.remoteAPI(identity, admits: connections.admits), tcp: NWProtocolTCP.Options())
        parameters.allowLocalEndpointReuse = true
        parameters.includePeerToPeer = false
        let listener = try NWListener(using: parameters, on: NWEndpoint.Port(rawValue: port) ?? .any)
        let http = Self.http(api, limits: limits, caller: connections.caller) { channel in
            guard let spki = DeviceTLS.peerKey(of: channel) else { return false }
            return connections.identify(channel, as: DeviceFingerprint(spki: spki))
        }
        let group = NIOTSEventLoopGroup(loopCount: 1)
        do {
            channel = try await NIOTSListenerBootstrap(group: group)
                .childChannelInitializer { channel in
                    guard let peer = gate.peer(of: channel) else { return channel.close() }
                    connections.open(channel, from: peer.source)
                    channel.closeFuture.whenComplete { _ in connections.close(channel) }
                    return http.setup(channel: channel, logger: RemoteAPI.silent).map { value in
                        let serving = Task { await http.handle(value: value, logger: RemoteAPI.silent) }
                        // An answer that waits for something ends with the client that asked.
                        channel.closeFuture.whenComplete { _ in serving.cancel() }
                    }
                }
                .withNWListener(listener).get()
        } catch {
            try? await group.shutdownGracefully()
            throw error
        }
        self.group = group
        self.gate = gate
        self.connections = connections
        self.port = Int(listener.port?.rawValue ?? port)
    }

    // `identify` runs once TLS is up, and closes the connection by its false.
    static func http(
        _ api: RemoteAPI, limits: Limits, caller: @escaping @Sendable (any Channel) -> RemoteCaller?,
        identify: @escaping @Sendable (any Channel) -> Bool
    ) -> HTTP1Channel {
        HTTP1Channel(
            responder: { request, writer, channel in
                let response = try await api.respond(to: request, from: caller(channel), on: channel)
                try await writer.write(response: response.head, body: response.body)
            },
            configuration: HTTP1Channel.Configuration(
                additionalChannelHandlers: [RemoteConnectionHandler(limits: limits.connection, identify: identify)],
                idleTimeout: RemoteHTTPServer.timeAmount(limits.idle),
                httpDecoderConfiguration: HTTP1Channel.Configuration.DecoderConfiguration(
                    maxHeaderFieldSize: limits.header, maxHeaderListSize: limits.header)))
    }

    public func update(_ state: RemoteHelperState) {
        gate.update(machineNetworks: state.machineNetworks)
        connections.update { $0.follow(state) }
    }

    public func close() async {
        try? await channel.close()
        try? await group.shutdownGracefully()
    }
}

extension DevicePeer {
    // One client's address however it connects.
    fileprivate var source: String {
        let address = remote.embeddedIPv4.map(IPAddress.ipv4) ?? remote
        return remoteScope.map { "\(address)%\($0)" } ?? "\(address)"
    }
}
