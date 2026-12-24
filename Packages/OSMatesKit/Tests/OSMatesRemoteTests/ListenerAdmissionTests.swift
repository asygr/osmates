import Foundation
import Network
import OSMatesApplication
import OSMatesDomain
import OSMatesExpectations
import OSMatesMCP
import OSMatesTesting
import Synchronization
import Testing

@testable import OSMatesRemote

// What a listener decides before it knows who connects: the filter on each connection's four facts, then the limits
// (ADR-0151 point 2).
@Suite(.timeLimit(.minutes(1))) struct ListenerAdmissionTests {
    static let loopback = IPRange("127.0.0.0/8")!

    func listen(
        security: DeviceListener.Security = .plain(peer: { _ in nil }), machineNetworks: [IPRange] = [],
        admits: @escaping @Sendable (DevicePeer, DevicePeerFilter) -> Bool = { peer, filter in filter.admits(peer) },
        limits: DeviceListener.Limits = DeviceListener.Limits()
    ) async throws -> DeviceListener {
        let service = FakeRemoteDeviceHelper(paired: [])
        let host = DeviceHost(
            name: "Studio", spki: DeviceProtocolTests.spki(), service: service, requests: service,
            sessions: DeviceMCPSessions(
                opener: FakeRemoteSessionOpener(profile: .full),
                makeServer: MCPEndpoint.sessionServer(
                    version: "1.0", recognizer: FakeTextRecognizer(), macName: "Studio")),
            trust: DeviceTrust())
        return try await DeviceListener(
            port: 0, security: security, host: host, advertises: false,
            state: Self.state(machineNetworks), admits: admits, limits: limits)
    }

    static func state(_ machineNetworks: [IPRange]) -> RemoteHelperState {
        RemoteHelperState(sequence: 1, settings: RemoteSettings(network: true), machineNetworks: machineNetworks)
    }

    // What a plain request gets, and whether the listener closed the connection.
    func ask(_ port: Int, _ head: String = "GET / HTTP/1.1\r\nHost: studio\r\n\r\n") async throws -> (String, Bool) {
        let peer = try await LoopbackPeer.connected(to: port)
        try await peer.send(head)
        return await peer.readUntilClosed()
    }

    // Gone without a byte while the peer said nothing. One the listener takes stays open past the peer's wait.
    func isRefused(_ port: Int) async throws -> Bool {
        let peer = try await LoopbackPeer.connected(to: port)
        var (text, closed) = ("", false)
        // A close of a connection that never started can come as a reset.
        let took = await ContinuousClock().measure { (text, closed) = await peer.readUntilClosed() }
        return text.isEmpty && (closed || took < LoopbackPeer.limit)
    }

    // A phone at fe80::1%en0 and a guest at fe80::1%bridge100 differ in the scope alone, so none of the four may go.
    @Test func eachConnectionsFourFactsAreKnownBeforeItStarts() async throws {
        let seen = Mutex<[DevicePeer]>([])
        let listener = try await listen(admits: { peer, _ in
            seen.withLock { $0.append(peer) }
            return false
        })
        let port = try #require(NWEndpoint.Port(rawValue: UInt16(listener.port)))
        for (index, host) in ["127.0.0.1", "::1", "fe80::1%lo0"].enumerated() {
            let connection = NWConnection(host: NWEndpoint.Host(host), port: port, using: .tcp)
            connection.start(queue: .global())
            try await eventually(timeout: .seconds(10)) { seen.withLock { $0.count } > index }
            connection.cancel()
        }
        #expect(
            seen.withLock { $0 } == [
                DevicePeer(remote: IPAddress("127.0.0.1")!, local: IPAddress("127.0.0.1")!, interface: "lo0"),
                DevicePeer(remote: IPAddress("::1")!, local: IPAddress("::1")!, interface: "lo0"),
                DevicePeer(
                    remote: IPAddress("fe80::1")!, remoteScope: "lo0", local: IPAddress("fe80::1")!, interface: "lo0"),
            ])
        await listener.close()
    }

    @Test func aMachineNetworksPeerGetsNoByteFromTheStateThatNamesItOn() async throws {
        let listener = try await listen(machineNetworks: [Self.loopback])
        #expect(try await isRefused(listener.port))
        #expect(listener.connectionCount == 0)

        listener.update(Self.state([]))
        #expect(try await ask(listener.port).0.hasPrefix("HTTP/1.1 404"))

        listener.update(Self.state([Self.loopback]))
        #expect(try await isRefused(listener.port))
        await listener.close()
    }

    // The first bytes a paired Mac's TLS sends.
    static func clientHello() async throws -> Data {
        let server = try LoopbackPeer.listening()
        let options = DeviceTLS.client(try DeviceTLSTests.identity(), pin: nil) { _ in }
        let connection = NWConnection(
            host: "127.0.0.1", port: try #require(NWEndpoint.Port(rawValue: server.port)),
            using: NWParameters(tls: options, tcp: NWProtocolTCP.Options()))
        connection.start(queue: .global())
        defer { connection.cancel() }
        return try await server.accept().read()
    }

    @Test func aMachineNetworksPeerGetsNoByteOfTheHandshake() async throws {
        let hello = try await Self.clientHello()
        let listener = try await listen(security: .tls(try DeviceTLSTests.identity()))
        let admitted = try await LoopbackPeer.connected(to: listener.port)
        try await admitted.write(hello)
        #expect(try await !admitted.read().isEmpty)

        listener.update(Self.state([Self.loopback]))
        let refused = try await LoopbackPeer.connected(to: listener.port)
        // The close can come before the write.
        try? await refused.write(hello)
        #expect(await refused.readAll().isEmpty)
        #expect(listener.connectionCount == 1, "the first alone")
        await listener.close()
    }

    func tailnetListener(
        machineNetworks: [IPRange] = [], admits: (@Sendable (DevicePeer, DevicePeerFilter) -> Bool)? = nil
    ) async throws -> TailnetWebListener {
        let service = FakePasskeyHelper()
        return try await TailnetWebListener(
            port: 0, security: .plain, addresses: [IPAddress("127.0.0.1")!],
            endpoint: WebEndpoint(
                site: TailnetWebTests.site, macName: "Studio", requests: service, service: service,
                sessions: WebSessions(), signer: nil),
            machineNetworks: machineNetworks, admits: admits)
    }

    @Test func aPeerOutsideTheTailnetGetsNoByteOfTheTailnetListener() async throws {
        let listener = try await tailnetListener()
        #expect(try await isRefused(listener.port))
        await listener.close()
    }

    @Test func aMachineNetworksPeerGetsNoByteOfTheTailnetListener() async throws {
        // Loopback is no tailnet, so the filter the listener keeps decides alone.
        let listener = try await tailnetListener(machineNetworks: [Self.loopback]) { peer, filter in
            filter.admits(peer)
        }
        #expect(try await isRefused(listener.port))

        listener.update(machineNetworks: [])
        #expect(try await ask(listener.port).0.hasPrefix("HTTP/1.1 421"))

        listener.update(machineNetworks: [Self.loopback])
        #expect(try await isRefused(listener.port))
        await listener.close()
    }

    @Test func aConnectionPastTheLimitClosesAndASilentOneGivesItsPlaceBack() async throws {
        let listener = try await listen(
            limits: DeviceListener.Limits(connections: 2, request: .milliseconds(1500)))
        let silent = try await LoopbackPeer.connected(to: listener.port)
        let partial = try await LoopbackPeer.connected(to: listener.port)
        try await partial.send("GET /v1/events HTTP/1.1\r\nHost: studio\r\n")
        try await eventually(timeout: .seconds(10)) { listener.connectionCount == 2 }
        #expect(try await isRefused(listener.port), "the third while two are open")

        for connection in [silent, partial] {
            let (text, closed) = await connection.readUntilClosed()
            #expect(text.isEmpty && closed, "no upgrade within the limit")
        }
        try await eventually(timeout: .seconds(10)) { listener.connectionCount == 0 }
        #expect(try await ask(listener.port).0.hasPrefix("HTTP/1.1 404"))
        await listener.close()
    }

    @Test func onlyAGETOfARouteUpgrades() async throws {
        let listener = try await listen()
        for line in ["POST /v1/events", "GET /v1/event", "GET /v1/events/x", "GET /"] {
            let (answer, closed) = try await ask(
                listener.port,
                "\(line) HTTP/1.1\r\nHost: studio\r\nConnection: Upgrade\r\nUpgrade: websocket\r\n"
                    + "Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\nSec-WebSocket-Version: 13\r\n\r\n")
            #expect(answer.hasPrefix("HTTP/1.1 404") && closed, "\(line): \(answer)")
        }
        await listener.close()
    }
}
