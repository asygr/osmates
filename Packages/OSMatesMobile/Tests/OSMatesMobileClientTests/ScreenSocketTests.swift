import Foundation
import OSMatesFakeMac
import OSMatesMobileApplication
import OSMatesMobileDevice
import OSMatesMobileDomain
import OSMatesMobileKeys
import OSMatesMobileTesting
import OSMatesRemoteProtocol
import OSMatesScreenViewer
import OSMatesScreenWire
import Testing

@testable import OSMatesMobileClient

// A screen's WebSocket over the same pinned TLS as the rest.
@Suite(.timeLimit(.minutes(1))) struct ScreenSocketTests {
    let server: TLSMac
    let keys: MemoryKeys

    init() async throws {
        server = try await TLSMac()
        keys = try MemoryKeys()
    }

    func connect() async throws -> any MacLink {
        let secret = Data(repeating: 7, count: 32)
        server.desk.open(.scan(secret: secret))
        let code = PairingLink(
            name: "Mac Studio", tlsKeyHash: server.pin.sha256, secret: secret, addresses: [server.address.text])
        let pairing = PairingClient(keys: keys, agent: agent)
        let conversation = try await pairing.ask(
            .code(try pairing.code(in: try #require(code.url).absoluteString)), as: phone, isFirst: true)
        defer { conversation.close() }
        server.desk.answer(allows: true)
        return try await MacConnector(keys: keys, agent: agent).connect(to: try await conversation.allowed()).link
    }

    @Test func messagesAndPingsGoBothWays() async throws {
        let link = try await connect()
        defer { link.close() }
        let channel = try await link.openScreen(of: "m1")
        let first = try HostMessage.decode(try await channel.receive())
        #expect(first == .displays([ScreenDisplay(id: 1, isPrimary: true, width: 1920, height: 1200)]))
        let screen = try #require(server.mac.api.screens.screen(of: "m1"))
        channel.send(try ViewerMessage.markSeen(1, milliseconds: 5).encoded())
        #expect(try await eventually { screen.messages == [.markSeen(1, milliseconds: 5)] })
        async let isAnswered = channel.ping()
        // A pong comes only while something reads.
        let status = try HostMessage.decode(try await channel.receive())
        #expect(status == .status(picture: 0, takesInput: true))
        _ = try await channel.receive()
        // Larger than URLSession takes unasked.
        let large = Data(repeating: 7, count: 3 << 20)
        screen.send(raw: large)
        #expect(try await channel.receive() == large)
        screen.end(.machineStopped)
        await #expect(throws: ChannelEnd(.machineStopped)) { try await channel.receive() }
        #expect(await isAnswered)
    }

    @Test func aTicketWorksOnceAndForItsMachine() async throws {
        let link = try await connect()
        defer { link.close() }
        server.mac.api.change("m2") { $0.summary.state = .init(.off) }
        await #expect {
            _ = try await link.openScreen(of: "m2")
        } throws: { error in
            if case .refused(let problem) = error as? MacFailure { problem.code == "machineNotRunning" } else { false }
        }
        #expect(server.mac.api.screens.open("/v1/sockets/screen1", by: "somebody") == nil)
    }

    @Test func theSocketEndsWithTheLink() async throws {
        let link = try await connect()
        let channel = try await link.openScreen(of: "m1")
        _ = try await channel.receive()
        link.close()
        await #expect(throws: ChannelEnd.self) {
            while true { _ = try await channel.receive() }
        }
    }
}
