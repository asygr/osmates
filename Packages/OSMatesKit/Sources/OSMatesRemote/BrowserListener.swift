import Foundation
import HTTPTypes
import Hummingbird
import HummingbirdCore
import NIOCore
import NIOHTTP1
import NIOTransportServices
import Network
import OSMatesApplication
import OSMatesDomain
import OSMatesRemoteProtocol

// A tailnet listener the service keeps in step with osmatesd's machine networks.
public protocol TailnetListening: RemoteListener {
    func update(machineNetworks: [IPRange]) async
}

// The page at this Mac's tailnet name and the remote API for it, on port 7332, with TLS ending here under Tailscale's
// certificate (docs/remote-protocol.md, Browsers; ADR-0278). A connection must have come to one of this Mac's tailnet
// addresses from the tailnet's range, and not from a machine network, before TLS begins.
public final class BrowserListener: TailnetListening, Sendable {
    enum Security: Sendable {
        case tls(TailnetIdentity)
        // Tests' plain TCP.
        case plain
    }

    struct Limits: Sendable {
        var connections = 64
        var perAddress = 16
        var http = RemoteAPIListener.Limits()
    }

    // 100.64.0.0/10 and fd7a:115c:a1e0::/48, the ranges Tailscale gives its nodes.
    static let tailnetRanges = ["100.64.0.0/10", "fd7a:115c:a1e0::/48"].compactMap { IPRange($0) }

    private let group: NIOTSEventLoopGroup
    private let channel: any Channel
    private let gate: PeerGate
    public let port: Int

    public convenience init(
        _ found: TailnetSelf, identity: TailnetIdentity, macName: String,
        service: any RemotePasskeyHelperService & DeviceCallService, sessions: BrowserSessions, push: any PushSigner,
        authorizer: CloudAuthorizer?, machineNetworks: [IPRange], activity: @escaping @Sendable () -> Void = {}
    ) async throws {
        try await self.init(
            security: .tls(identity),
            site: try BrowserSite(
                found.name, macName: macName, service: service, calls: service, sessions: sessions, push: push,
                authorizer: authorizer, activity: activity),
            machineNetworks: machineNetworks
        ) { peer, filter in Self.admits(peer, addresses: found.addresses, filter: filter) }
    }

    // `admits` decides before TLS.
    init(
        port: UInt16 = TailnetListener.port, security: Security, site: BrowserSite, machineNetworks: [IPRange],
        limits: Limits = Limits(), admits: @escaping @Sendable (DevicePeer, DevicePeerFilter) -> Bool
    ) async throws {
        let gate = PeerGate(machineNetworks: machineNetworks, admits: admits)
        let connections = BrowserConnections(limits: limits)
        let parameters: NWParameters
        switch security {
        case .tls(let identity): parameters = RemoteAPIListener.parameters(identity.serverOptions())
        case .plain: parameters = RemoteAPIListener.parameters(nil)
        }
        let listener = try NWListener(using: parameters, on: NWEndpoint.Port(rawValue: port) ?? .any)
        let http = RemoteHTTPChannel(
            requests: HTTP1Channel(responder: { request, writer, channel in
                let respond = { @Sendable in
                    await site.respond(to: request, from: connections.address(of: channel), on: channel)
                }
                // What changes something goes on when the page is closed.
                let isRead = request.method == .get || request.method == .head
                let response = isRead ? await respond() : await Task(operation: respond).value
                try await writer.write(response: response.head, body: response.body)
            }),
            limits: limits.http, sockets: { connections.session(on: $0)?.sockets }, identify: { _ in true },
            caller: { channel, head in
                guard let session = site.session(of: head) else { return nil }
                connections.bind(channel, to: session)
                return RemoteCaller(browser: session, address: connections.address(of: channel))
            }, whenRemoved: { channel, end in connections.session(on: channel)?.hold(channel, end) ?? false })
        let group = NIOTSEventLoopGroup(loopCount: 1)
        do {
            channel = try await NIOTSListenerBootstrap(group: group)
                .childChannelInitializer { channel in
                    guard let peer = gate.peer(of: channel), connections.open(channel, from: peer.source) else {
                        return channel.close()
                    }
                    channel.closeFuture.whenComplete { _ in connections.close(channel) }
                    return channel.eventLoop.makeCompletedFuture {
                        let kind = try http.setup(channel: channel)
                        let serving = Task { await http.serve(kind) }
                        // An answer that waits for something ends with the page that asked.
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
        self.port = Int(listener.port?.rawValue ?? port)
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

// What one name serves, from a parsed head to an answer.
struct BrowserSite: Sendable {
    let gate: BrowserGate
    let files: BrowserFiles
    let sessions: BrowserSessions
    private let api: RemoteAPI
    private let activity: @Sendable () -> Void

    init(
        _ name: TailnetName, macName: String, service: any RemotePasskeyHelperService,
        calls: any DeviceCallService, sessions: BrowserSessions, push: any PushSigner,
        authorizer: CloudAuthorizer? = nil, rates: RemoteRequestRates = RemoteRequestRates(),
        activity: @escaping @Sendable () -> Void = {}
    ) throws {
        gate = BrowserGate(site: name)
        files = BrowserFiles(site: name)
        self.sessions = sessions
        self.activity = activity
        let services = BrowserServices(
            signIn: PasskeySignIn(site: name, macName: macName, service: service, sessions: sessions),
            sessions: sessions, service: service, push: push, authorizer: authorizer)
        api = try RemoteAPI(
            service: calls, operations: RemoteOperations(service: calls, browser: services), rates: rates)
    }

    // Of a WebSocket's handshake, which is refused without a word when it isn't this page's.
    func session(of head: HTTPRequestHead) -> BrowserSession? {
        let head = BrowserGate.Head(head)
        guard gate.refusal(of: head) == nil else { return nil }
        return sessions.session(BrowserGate.session(in: head))
    }

    func respond(to request: Request, from address: String, on channel: any Channel) async -> Response {
        var response: Response
        do {
            response = try await answer(request, from: address, on: channel)
        } catch {
            // With a body it may not have read, so nothing else comes on this connection.
            guard let (head, body) = try? RemoteAnswer.encoded(ProblemError(answering: error), isLast: true) else {
                return Response(status: .internalServerError)
            }
            response = Response(status: head.status, headers: head.headerFields, body: .init(byteBuffer: body))
        }
        files.protect(&response.headers)
        return response
    }

    private func answer(_ request: Request, from address: String, on channel: any Channel) async throws -> Response {
        let head = BrowserGate.Head(request.head)
        if let refusal = gate.refusal(of: head) { throw refusal }
        guard let path = request.head.path, path.hasPrefix("/v1/") || path == "/hello" else {
            return try files.answer(request.head)
        }
        activity()
        let caller = RemoteCaller(browser: sessions.session(BrowserGate.session(in: head)), address: address)
        return try await api.respond(to: request, from: { caller }, on: channel)
    }
}

// The page's open connections, with the limits on them, and the session of each WebSocket.
final class BrowserConnections: Sendable {
    private struct Connection {
        var address: String
        var session: BrowserSession?
    }

    private let limits: BrowserListener.Limits
    private let state = Shared([ObjectIdentifier: Connection]())

    init(limits: BrowserListener.Limits) { self.limits = limits }

    // False once there are as many as may be.
    func open(_ channel: any Channel, from address: String) -> Bool {
        state.withLock { state in
            guard state.count < limits.connections,
                state.values.count(where: { $0.address == address }) < limits.perAddress
            else { return false }
            state[ObjectIdentifier(channel)] = Connection(address: address)
            return true
        }
    }

    func close(_ channel: any Channel) {
        let session = state.withLock { $0.removeValue(forKey: ObjectIdentifier(channel))?.session }
        session?.release(channel, at: .now)
    }

    func bind(_ channel: any Channel, to session: BrowserSession) {
        state.withLock { $0[ObjectIdentifier(channel)]?.session = session }
    }

    func address(of channel: any Channel) -> String {
        state.withLock { $0[ObjectIdentifier(channel)]?.address ?? "" }
    }

    func session(on channel: any Channel) -> BrowserSession? {
        state.withLock { $0[ObjectIdentifier(channel)]?.session }
    }
}
