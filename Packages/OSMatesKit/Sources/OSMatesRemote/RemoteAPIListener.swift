import Foundation
import Hummingbird
import HummingbirdCore
import NIOCore
import NIOTransportServices
import Network
import OSMatesApplication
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
    private let reports: RemoteReports
    private let serving: DeviceCall
    public let port: Int

    private let sockets: RemoteSockets?
    private let events: RemoteEvents?

    // `screen` reads the worker's socket behind a view, and `terminal` the stream to a machine's SSH port.
    public convenience init(
        port: UInt16 = NetworkListener.port, identity: DeviceIdentity, state: RemoteHelperState,
        service: any DeviceCallService & DeviceScreenOpener & DeviceTerminalOpener,
        agents: (any DeviceMCPEndpoint)? = nil, advertises: Bool,
        screen: @escaping @Sendable (FileHandle) -> any ViewChannel,
        terminal: @escaping @Sendable (FileHandle) throws -> any HostStream
    ) async throws {
        let sockets = RemoteSockets(
            screens: service,
            terminals: .init(opener: service, stream: terminal) { id in
                _ = try? await service.answer(.terminalClosed(id))
            }, channel: screen)
        let events = RemoteEvents(service: service)
        try await self.init(
            port: port, identity: identity, state: state, service: service,
            api: RemoteAPI(
                service: service, operations: RemoteOperations(service: service, events: events, sockets: sockets),
                agents: agents),
            sockets: sockets, events: events, advertises: advertises)
    }

    // `admits` decides before TLS.
    init(
        port: UInt16, identity: DeviceIdentity, state: RemoteHelperState, service: any DeviceCallService,
        api: RemoteAPI, sockets: RemoteSockets? = nil, events: RemoteEvents? = nil, advertises: Bool = false,
        admits: @escaping @Sendable (DevicePeer, DevicePeerFilter) -> Bool = { peer, filter in filter.admits(peer) },
        limits: Limits = Limits(), now: @escaping @Sendable () -> Date = { .now }
    ) async throws {
        let gate = PeerGate(machineNetworks: state.machineNetworks, admits: admits)
        guard let key = DeviceTLSKey(spki: identity.spki) else { throw NoTLSKey() }
        let reports = RemoteReports(to: service)
        sockets?.update(paired: Set(state.api.devices.map(\.id)))
        let connections = RemoteConnections(
            RemoteAdmission(state.api), limits: limits.connections, now: now, report: reports.send)
        let parameters = Self.parameters(DeviceTLS.remoteAPI(identity, admits: connections.admits))
        let listener = try NWListener(using: parameters, on: NWEndpoint.Port(rawValue: port) ?? .any)
        if advertises {
            listener.service = NWListener.Service(
                name: nil, type: NetworkListener.serviceType, domain: nil, txtRecord: NWTXTRecord(["v": "2"]))
        }
        let http = RemoteHTTPChannel(
            requests: Self.requests(api, caller: connections.caller, note: connections.note, reports: reports),
            limits: limits, sockets: { _ in sockets },
            identify: { channel in
                guard let key = DeviceTLS.peerKey(of: channel).flatMap(DeviceTLSKey.init) else { return false }
                return connections.identify(channel, as: key)
            }, caller: { channel, _ in connections.caller(on: channel) }, whenRemoved: connections.whenRemoved)
        let group = NIOTSEventLoopGroup(loopCount: 1)
        do {
            channel = try await NIOTSListenerBootstrap(group: group)
                .childChannelInitializer { channel in
                    guard let peer = gate.peer(of: channel) else { return channel.close() }
                    connections.open(channel, from: peer.source)
                    channel.closeFuture.whenComplete { _ in connections.close(channel) }
                    return channel.eventLoop.makeCompletedFuture {
                        let kind = try http.setup(channel: channel)
                        let serving = Task { await http.serve(kind) }
                        // An answer that waits for something ends with the client that asked.
                        channel.closeFuture.whenComplete { _ in serving.cancel() }
                    }
                }
                .withNWListener(listener).get()
        } catch {
            await reports.finish()
            try? await group.shutdownGracefully()
            throw error
        }
        self.group = group
        self.gate = gate
        self.connections = connections
        self.reports = reports
        self.sockets = sockets
        self.events = events
        self.port = Int(listener.port?.rawValue ?? port)
        serving = .serving(DeviceListenerReport(key: key, port: self.port))
        reports.send(serving)
    }

    private struct NoTLSKey: Error {}

    static func parameters(_ tls: NWProtocolTLS.Options?) -> NWParameters {
        let tcp = NWProtocolTCP.Options()
        // Without it the end of each picture waits a round trip for the answer to what went before (RFC 896).
        tcp.noDelay = true
        let parameters = NWParameters(tls: tls, tcp: tcp)
        parameters.allowLocalEndpointReuse = true
        parameters.includePeerToPeer = false
        return parameters
    }

    static func requests(
        _ api: RemoteAPI, caller: @escaping @Sendable (any Channel) -> RemoteCaller?,
        note: @escaping @Sendable (UserAgentField, any Channel) -> Void = { _, _ in }, reports: RemoteReports? = nil
    ) -> HTTP1Channel {
        HTTP1Channel(responder: { request, writer, channel in
            if let agent = request.headers[.userAgent].flatMap(UserAgentField.init) { note(agent, channel) }
            let respond = { @Sendable in
                try await RemoteCaller.$reports.withValue(reports) {
                    try await api.respond(to: request, from: { caller(channel) }, on: channel)
                }
            }
            // What changes something goes on when its client leaves: the device asks again with the same key and gets
            // the answer.
            let isRead = request.method == .get || request.method == .head
            let response = isRead ? try await respond() : try await Task(operation: respond).value
            try await writer.write(response: response.head, body: response.body)
        })
    }

    public func update(_ state: RemoteHelperState) {
        gate.update(machineNetworks: state.machineNetworks)
        sockets?.update(paired: Set(state.api.devices.map(\.id)))
        connections.update { $0.follow(state.api) }
        // An osmatesd that started since, or one that couldn't read its keys.
        guard state.api.macID == nil else { return }
        reports.send(serving)
        connections.reportAll()
    }

    // What osmatesd was still to hear of the connections reaches it first.
    public func close() async {
        try? await channel.close()
        events?.close()
        await sockets?.close()
        connections.endAll()
        await reports.finish()
        try? await group.shutdownGracefully()
    }
}

extension DevicePeer {
    // One client's address however it connects.
    var source: String {
        let address = remote.embeddedIPv4.map(IPAddress.ipv4) ?? remote
        return remoteScope.map { "\(address)%\($0)" } ?? "\(address)"
    }
}
