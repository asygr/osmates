import Hummingbird
import HummingbirdCore
import NIOCore
import NIOHTTP1
import NIOHTTPTypes
import NIOHTTPTypesHTTP1
import NIOWebSocket
import OSMatesApplication
import OSMatesScreenWire
import Synchronization

// One connection of the remote API: Hummingbird's requests, or the WebSocket of a ticket when its first request asks
// for it. Hummingbird's own setup has no place for an upgrade (ADR-0267), so the handlers it adds are added here.
struct RemoteHTTPChannel: Sendable {
    enum Kind: Sendable {
        case requests(HTTP1Channel.Value)
        case socket
    }

    // What is behind the ticket the first request came with, until the WebSocket has it.
    private final class Taken: Sendable {
        private let behind = Mutex<SocketBehind?>(nil)

        deinit { take()?.close() }

        var subprotocol: String? { behind.withLock { $0?.subprotocol } }

        func put(_ behind: SocketBehind) { self.behind.withLock { $0 = behind } }
        func take() -> SocketBehind? { behind.withLock { $0.take() } }
    }

    let requests: HTTP1Channel
    let limits: RemoteAPIListener.Limits
    // Of the connection's caller.
    let sockets: @Sendable (any Channel) -> RemoteSockets?
    // Runs once TLS is up, and closes the connection by its false.
    let identify: @Sendable (any Channel) -> Bool
    // With the head of its first request, which holds a browser's cookie.
    let caller: @Sendable (any Channel, HTTPRequestHead) -> RemoteCaller?
    // False for a connection that was closed meanwhile; else the closure runs when its device is removed.
    let whenRemoved: @Sendable (any Channel, @escaping @Sendable () -> Void) -> Bool

    // On the channel's loop. The kind comes with the first request.
    func setup(channel: any Channel) throws -> EventLoopFuture<Kind> {
        let limits = limits
        let ticket = Taken()
        let upgrade = NIOTypedHTTPServerUpgradeConfiguration<Kind>(upgraders: [upgrader(ticket)]) { channel in
            channel.eventLoop.makeCompletedFuture {
                let pipeline = channel.pipeline.syncOperations
                try pipeline.addHandler(HTTP1ToHTTPServerCodec(secure: false))
                try pipeline.addHandler(HTTPConnectionStateHandler(idleTimeout: limits.idle, logger: RemoteAPI.silent))
                return .requests(
                    try NIOAsyncChannel(
                        wrappingChannelSynchronously: channel, configuration: .init(isOutboundHalfClosureEnabled: true))
                )
            }
        }
        var configuration = NIOUpgradableHTTPServerPipelineConfiguration(upgradeConfiguration: upgrade)
        configuration.enablePipelining = false
        configuration.enableErrorHandling = false
        configuration.enableResponseHeaderValidation = false
        configuration.decoderConfiguration.maxHeaderFieldSize = limits.header
        configuration.decoderConfiguration.maxHeaderListSize = limits.header
        let pipeline = channel.pipeline.syncOperations
        let kind = try pipeline.configureUpgradableHTTPServerPipeline(configuration: configuration)
        try pipeline.addHandler(
            RemoteConnectionHandler(limits: limits.connection, identify: identify) { [self] channel, head in
                guard let subprotocols = Self.handshake(head), let device = caller(channel, head)?.id,
                    let behind = sockets(channel)?.take(head.uri, by: device, offering: subprotocols)
                else { return false }
                ticket.put(behind)
                return true
            },
            position: .before(pipeline.handler(type: NIOTypedHTTPServerUpgradeHandler<Kind>.self)))
        return kind
    }

    // To the end of its requests. A socket goes on by itself.
    func serve(_ kind: EventLoopFuture<Kind>) async {
        guard case .requests(let value)? = try? await kind.get() else { return }
        await requests.handle(value: value, logger: RemoteAPI.silent)
    }

    // The subprotocols of an RFC 6455 4.2.1 handshake. Any other request goes on to `openSocket`, which says what is
    // wrong.
    private static func handshake(_ head: HTTPRequestHead) -> [String]? {
        func values(_ name: String) -> [String] { head.headers[canonicalForm: name].map(String.init) }
        let isOne =
            head.method == .GET && head.version == .http1_1
            && values("connection").contains { $0.lowercased() == "upgrade" }
            && values("upgrade").map { $0.lowercased() } == ["websocket"]
            && head.headers["sec-websocket-version"] == ["13"] && head.headers["sec-websocket-key"].count == 1
            && !head.headers.contains(name: "transfer-encoding") && (values("content-length").allSatisfy { $0 == "0" })
        return isOne ? values("sec-websocket-protocol") : nil
    }

    private func upgrader(_ ticket: Taken) -> NIOTypedWebSocketServerUpgrader<Kind> {
        let (sockets, whenRemoved) = (sockets, whenRemoved)
        return NIOTypedWebSocketServerUpgrader(
            maxFrameSize: ScreenWire.largestToHost, enableAutomaticErrorHandling: false,
            shouldUpgrade: { channel, _ in
                channel.eventLoop.makeSucceededFuture(
                    ticket.subprotocol.map { ["Sec-WebSocket-Protocol": $0] })
            },
            upgradePipelineHandler: { channel, _ in
                channel.eventLoop.makeCompletedFuture {
                    guard let behind = ticket.take() else { throw ChannelError.eof }
                    let sockets = sockets(channel)
                    let timing = sockets?.timing ?? ScreenSocket.Timing()
                    let socket: any RemoteSocket =
                        switch behind {
                        case .screen(let worker): ScreenSocket(channel: channel, worker: worker, timing: timing)
                        case .terminal(let stream): TerminalSocket(channel: channel, behind: stream, timing: timing)
                        }
                    // Removed since its ticket was taken: the other end hears it, and nothing behind it opens.
                    guard whenRemoved(channel, { socket.end(.deviceRemoved) }) else {
                        socket.end(.deviceRemoved)
                        return .socket
                    }
                    sockets?.follow(socket)
                    try socket.start()
                    return .socket
                }
            })
    }
}
