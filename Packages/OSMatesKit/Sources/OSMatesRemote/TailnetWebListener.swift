import Foundation
import NIOCore
import NIOHTTP1
import NIOTransportServices
import NIOWebSocket
import Network
import OSMatesApplication
import OSMatesDomain

// What the tailnet's name serves: its requests, and which of them become a WebSocket.
public protocol TailnetEndpoint: RemoteEndpoint {
    // What serves the upgraded connection; nil leaves the request to `respond`, whose answer says why.
    func upgrade(_ head: HTTPHead) async -> (@Sendable (any DeviceChannel) async -> Void)?
}

// HTTPS on port 7332 for the browser at this Mac's tailnet name, with TLS ending here under Tailscale's certificate,
// and a signed-in page's view as a WebSocket (ADR-0174). Before TLS a connection must have come to one of this Mac's
// tailnet addresses from the tailnet's range, and not from a machine network, as on the Device listener.
public final class TailnetWebListener: RemoteListener, Sendable {
    public enum Security: Sendable {
        case tls(TailnetIdentity)
        // Tests' plain TCP.
        case plain
    }

    // 100.64.0.0/10 and fd7a:115c:a1e0::/48, the ranges Tailscale gives its nodes.
    static let tailnetRanges = ["100.64.0.0/10", "fd7a:115c:a1e0::/48"].compactMap { IPRange($0) }

    private let group: NIOTSEventLoopGroup
    private let channel: any Channel
    private let gate: PeerGate
    public let port: Int

    // `admits` decides before TLS; nil is this Mac's tailnet addresses and its own filter of machine networks.
    public init(
        port: UInt16 = TailnetListener.port, security: Security, addresses: [OSMatesDomain.IPAddress],
        endpoint: any TailnetEndpoint, machineNetworks: [IPRange],
        admits: (@Sendable (DevicePeer, DevicePeerFilter) -> Bool)? = nil,
        limits: RemoteHTTPServer.Limits = RemoteHTTPServer.Limits(body: TailnetListener.maximumBody)
    ) async throws {
        let group = NIOTSEventLoopGroup(loopCount: 1)
        let open = RemoteHTTPServer.Count()
        let gate = PeerGate(machineNetworks: machineNetworks) { peer, filter in
            admits?(peer, filter) ?? Self.admits(peer, addresses: addresses, filter: filter)
        }
        let parameters: NWParameters
        switch security {
        case .tls(let identity): parameters = NWParameters(tls: identity.serverOptions(), tcp: NWProtocolTCP.Options())
        case .plain: parameters = .tcp
        }
        parameters.allowLocalEndpointReuse = true
        parameters.includePeerToPeer = false
        let listener: NWListener
        do {
            listener = try NWListener(using: parameters, on: NWEndpoint.Port(rawValue: port) ?? .any)
        } catch {
            try? await group.shutdownGracefully()
            throw error
        }
        do {
            channel = try await NIOTSListenerBootstrap(group: group)
                .childChannelInitializer { channel in
                    guard gate.peer(of: channel) != nil else { return channel.close() }
                    guard open.admit(below: limits.connections) else { return channel.close() }
                    channel.closeFuture.whenComplete { _ in open.release() }
                    let upgrader = Self.upgrader(endpoint)
                    return channel.eventLoop.makeCompletedFuture {
                        let pipeline = channel.pipeline.syncOperations
                        try pipeline.configureHTTPServerPipeline(
                            withServerUpgrade: (
                                upgraders: [upgrader],
                                completionHandler: { context in
                                    context.pipeline.syncOperations.removeHandler(name: Self.exchange, promise: nil)
                                }
                            ),
                            withErrorHandling: true)
                        try pipeline.addHandler(
                            HTTPExchangeHandler(
                                endpoint: endpoint, limits: limits, peer: RemoteHTTPServer.peer(of: channel)),
                            name: Self.exchange)
                    }
                }
                .withNWListener(listener).get()
        } catch {
            try? await group.shutdownGracefully()
            throw error
        }
        self.group = group
        self.gate = gate
        self.port = Int(listener.port?.rawValue ?? port)
    }

    static let exchange = "exchange"

    // A message from the browser is at most this, fragments and all; its view messages are a few hundred bytes.
    static let maximumViewFrame = ViewRelay.deviceBacklog

    // A refused upgrade goes on as the request it is. The socket keeps a paired Mac's view's water marks and bounds.
    static func upgrader(_ endpoint: any TailnetEndpoint) -> NIOWebSocketServerUpgrader {
        let admitted = Shared<(@Sendable (any DeviceChannel) async -> Void)?>(nil)
        return NIOWebSocketServerUpgrader(
            maxFrameSize: maximumViewFrame, automaticErrorHandling: true,
            shouldUpgrade: { channel, head in
                let promise = channel.eventLoop.makePromise(of: HTTPHeaders?.self)
                let request = HTTPHead(
                    method: head.method.rawValue, target: head.uri,
                    fields: head.headers.map { HTTPField($0.name, $0.value) })
                Task {
                    let serve = await endpoint.upgrade(request)
                    admitted.withLock { $0 = serve }
                    promise.succeed(serve == nil ? nil : HTTPHeaders())
                }
                return promise.futureResult
            },
            upgradePipelineHandler: { channel, _ in
                guard let serve = admitted.withLock({ $0 }) else { return channel.close() }
                do {
                    let socket = try DeviceSocket.install(
                        on: channel, masks: false, backlog: maximumViewFrame, framing: .binary(textFirst: 0))
                    Task {
                        await serve(socket)
                        try? await channel.close()
                    }
                    return channel.eventLoop.makeSucceededVoidFuture()
                } catch {
                    return channel.eventLoop.makeFailedFuture(error)
                }
            })
    }

    // A tailnet peer to one of this Mac's tailnet addresses, and none of a machine network's.
    static func admits(_ peer: DevicePeer, addresses: [OSMatesDomain.IPAddress], filter: DevicePeerFilter) -> Bool {
        guard let local = peer.local, addresses.contains(local),
            tailnetRanges.contains(where: { $0.contains(peer.remote) })
        else { return false }
        return filter.admits(peer)
    }

    public func update(machineNetworks: [IPRange]) {
        gate.update(machineNetworks: machineNetworks)
    }

    public func close() async {
        try? await channel.close()
        try? await group.shutdownGracefully()
    }
}
