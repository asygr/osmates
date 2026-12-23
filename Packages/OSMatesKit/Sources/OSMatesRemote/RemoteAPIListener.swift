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

    public convenience init(
        port: UInt16, identity: DeviceIdentity, state: RemoteHelperState, service: any DeviceCallService
    ) async throws {
        try await self.init(
            port: port, identity: identity, state: state, service: service, api: RemoteAPI(service: service))
    }

    // `admits` decides before TLS.
    init(
        port: UInt16, identity: DeviceIdentity, state: RemoteHelperState, service: any DeviceCallService,
        api: RemoteAPI,
        admits: @escaping @Sendable (DevicePeer, DevicePeerFilter) -> Bool = { peer, filter in filter.admits(peer) },
        limits: Limits = Limits(), now: @escaping @Sendable () -> Date = { .now }
    ) async throws {
        let gate = PeerGate(machineNetworks: state.machineNetworks, admits: admits)
        guard let key = DeviceTLSKey(spki: identity.spki) else { throw NoTLSKey() }
        let reports = RemoteReports(to: service)
        let connections = RemoteConnections(
            RemoteAdmission(state.api), limits: limits.connections, now: now, report: reports.send)
        let parameters = NWParameters(
            tls: DeviceTLS.remoteAPI(identity, admits: connections.admits), tcp: NWProtocolTCP.Options())
        parameters.allowLocalEndpointReuse = true
        parameters.includePeerToPeer = false
        let listener = try NWListener(using: parameters, on: NWEndpoint.Port(rawValue: port) ?? .any)
        let http = Self.http(
            api, limits: limits, caller: connections.caller, note: connections.note, reports: reports
        ) { channel in
            guard let key = DeviceTLS.peerKey(of: channel).flatMap(DeviceTLSKey.init) else { return false }
            return connections.identify(channel, as: key)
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
            await reports.finish()
            try? await group.shutdownGracefully()
            throw error
        }
        self.group = group
        self.gate = gate
        self.connections = connections
        self.reports = reports
        self.port = Int(listener.port?.rawValue ?? port)
        serving = .serving(DeviceListenerReport(key: key, port: self.port))
        reports.send(serving)
    }

    private struct NoTLSKey: Error {}

    // `identify` runs once TLS is up, and closes the connection by its false.
    static func http(
        _ api: RemoteAPI, limits: Limits, caller: @escaping @Sendable (any Channel) -> RemoteCaller?,
        note: @escaping @Sendable (UserAgentField, any Channel) -> Void = { _, _ in }, reports: RemoteReports? = nil,
        identify: @escaping @Sendable (any Channel) -> Bool
    ) -> HTTP1Channel {
        HTTP1Channel(
            responder: { request, writer, channel in
                if let agent = request.headers[.userAgent].flatMap(UserAgentField.init) { note(agent, channel) }
                let respond = { @Sendable in
                    try await RemoteCaller.$reports.withValue(reports) {
                        try await api.respond(to: request, from: { caller(channel) }, on: channel)
                    }
                }
                // What changes something goes on when its client leaves: the device asks again with the same key and
                // gets the answer.
                let isRead = request.method == .get || request.method == .head
                let response = isRead ? try await respond() : try await Task(operation: respond).value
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
        connections.update { $0.follow(state.api) }
        // An osmatesd that started since, or one that couldn't read its keys.
        guard state.api.macID == nil else { return }
        reports.send(serving)
        connections.reportAll()
    }

    // What osmatesd was still to hear of the connections reaches it first.
    public func close() async {
        try? await channel.close()
        connections.endAll()
        await reports.finish()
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
