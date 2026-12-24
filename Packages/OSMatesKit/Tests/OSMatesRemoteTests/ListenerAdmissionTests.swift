import Foundation
import OSMatesDomain
import OSMatesExpectations
import OSMatesTesting
import Testing

@testable import OSMatesRemote

// What the listener at the tailnet name decides before it knows who connects (ADR-0174).
@Suite(.timeLimit(.minutes(1))) struct ListenerAdmissionTests {
    static let loopback = IPRange("127.0.0.0/8")!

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

    func tailnetListener(
        machineNetworks: [IPRange] = [],
        admits: @escaping @Sendable (DevicePeer, DevicePeerFilter) -> Bool = { peer, filter in
            BrowserListener.admits(peer, addresses: [IPAddress("127.0.0.1")!], filter: filter)
        }
    ) async throws -> BrowserListener {
        try await BrowserListener(
            port: 0, security: .plain, site: BrowserMac().site, machineNetworks: machineNetworks, admits: admits)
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
}
