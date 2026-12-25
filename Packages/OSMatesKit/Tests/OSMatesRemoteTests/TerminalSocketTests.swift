import Foundation
import Network
import OSMatesDomain
import OSMatesExpectations
import OSMatesPlatform
import OSMatesRemoteProtocol
import OSMatesScreenWire
import OSMatesTesting
import Testing

@testable import OSMatesApplication
@testable import OSMatesRemote

// A terminal's ticket and WebSocket through the listener over real sockets, with the test as the machine's sshd
// (docs/remote-protocol.md section 5.2).
@Suite(.timeLimit(.minutes(1))) struct TerminalSocketTests {
    private let studio: DeviceIdentity
    private let phone: DeviceIdentity
    private let mac: ScreenWorld

    init() throws {
        studio = try DeviceIdentity.inMemory()
        phone = try DeviceIdentity.inMemory()
        mac = ScreenWorld([phone])
    }

    private func listen(timing: ScreenSocket.Timing = ScreenSocket.Timing()) async throws -> RemoteAPIListener {
        let sockets = RemoteSockets(
            screens: mac,
            terminals: .init(opener: mac, stream: { try SocketPairs.stream($0) }) { [mac] in
                _ = try? await mac.answer(.terminalClosed($0))
            }, timing: timing, channel: { SocketPairs.screen($0) })
        let listener = try await RemoteAPIListener(
            port: 0, identity: studio, state: ScreenWorld.state([phone]), service: mac,
            api: RemoteAPI(service: mac, operations: RemoteOperations(service: mac, sockets: sockets)),
            sockets: sockets)
        try await mac.isServing()
        return listener
    }

    private func ticket(_ listener: RemoteAPIListener) async throws -> String {
        let body = #"{"publicKey":"ecdsa-sha2-nistp256 AAAA"}"#
        let client = RemoteAPIClient(listener.port, as: phone)
        client.send(
            "POST /v1/machines/build-01/terminals HTTP/1.1\r\nHost: studio\r\nContent-Type: application/json\r\n"
                + "Content-Length: \(body.utf8.count)\r\n\r\n\(body)")
        let answer = try #require(try await client.answer())
        #expect(answer.status == 201)
        let terminal = try #require(try JSONSerialization.jsonObject(with: answer.body) as? [String: Any])
        #expect(terminal["userName"] as? String == "me")
        let socket = try #require(terminal["socket"] as? [String: Any])
        #expect(socket["protocol"] as? String == TerminalWire.subprotocol)
        return try #require(socket["path"] as? String)
    }

    private func opened(_ listener: RemoteAPIListener, answersPings: Bool = true) async throws
        -> (ScreenSocketClient, any HostStream)
    {
        let path = try await ticket(listener)
        let machine = try #require(mac.shells.withLock { $0.last })
        let client = ScreenSocketClient(
            listener.port, path, as: phone, answersPings: answersPings, subprotocol: TerminalWire.subprotocol)
        try await eventually { client.isReady }
        return (client, machine)
    }

    private func read(_ count: Int, from machine: any HostStream) async throws -> Data {
        var data = Data()
        while data.count < count, let more = try await machine.read(upTo: count - data.count) { data += more }
        return data
    }

    @Test func bytesGoThroughInOrderBothWays() async throws {
        let listener = try await listen()
        let (client, machine) = try await opened(listener)
        let typed = Data((0..<900_000).map { UInt8(truncatingIfNeeded: $0 / 253) })
        for start in stride(from: 0, to: typed.count, by: 30_000) { client.send(typed[start..<start + 30_000]) }
        #expect(try await read(typed.count, from: machine) == typed)
        try await machine.write(typed)
        try await eventually { client.received.reduce(0) { $0 + $1.count } == typed.count }
        #expect(client.received.reduce(Data(), +) == typed)
        await listener.close()
        try await eventually { client.close == .goingAway && mac.ended.withLock { $0.count } == 1 }
    }

    // What sshd says last still arrives.
    @Test func theServersEndIsTheClients() async throws {
        let listener = try await listen()
        let (client, machine) = try await opened(listener)
        try await machine.write(Data("bye".utf8))
        machine.close(reset: false)
        try await eventually { client.close == .done }
        #expect(client.received.reduce(Data(), +) == Data("bye".utf8))
        await listener.close()
    }

    @Test func aRemovedDeviceIsOut() async throws {
        let listener = try await listen()
        let (client, machine) = try await opened(listener)
        listener.update(ScreenWorld.state([], removed: [phone], sequence: 2))
        try await eventually { client.close == .deviceRemoved }
        #expect(try await machine.read(upTo: 1) == nil)
        await listener.close()
    }

    @Test func textIsNoSSH() async throws {
        let listener = try await listen()
        let (client, _) = try await opened(listener)
        client.send(Data("hello".utf8), .text)
        try await eventually { client.close == .malformed }
        await listener.close()
    }

    @Test func aSilentClientIsOver() async throws {
        let listener = try await listen(timing: .init(ping: .milliseconds(50), silence: .milliseconds(300)))
        let (client, machine) = try await opened(listener, answersPings: false)
        try await eventually { client.close == .silent }
        #expect(try await machine.read(upTo: 1) == nil)
        await listener.close()
    }

    // A program that prints without end fills nothing but the two sockets, and typing waits for a busy machine.
    @Test func aMachineThatReadsNothingHoldsTheClientBack() async throws {
        let listener = try await listen()
        let (client, machine) = try await opened(listener)
        let sent = 4 << 20
        for _ in 0..<(sent >> 15) { client.send(Data(count: 1 << 15)) }
        try await Task.sleep(for: .milliseconds(300))
        #expect(client.close == nil)
        #expect(try await read(sent, from: machine).count == sent)
        await listener.close()
    }

    @Test func aTicketIsForATerminalAlone() async throws {
        let listener = try await listen()
        let path = try await ticket(listener)
        let screen = ScreenSocketClient(listener.port, path, as: phone)
        try await eventually { screen.hasEnded }
        let terminal = ScreenSocketClient(listener.port, path, as: phone, subprotocol: TerminalWire.subprotocol)
        try await eventually { terminal.isReady }
        await listener.close()
    }
}
