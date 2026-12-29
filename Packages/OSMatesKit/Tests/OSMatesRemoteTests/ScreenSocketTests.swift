import Foundation
import NIOCore
import NIOEmbedded
import NIOWebSocket
import OSMatesDomain
import OSMatesExpectations
import OSMatesPlatform
import OSMatesScreenWire
import OSMatesTesting
import Synchronization
import Testing

@testable import OSMatesApplication
@testable import OSMatesRemote

// A screen's ticket and WebSocket through the listener over real sockets, with the test as the machine's worker
// (docs/remote-protocol.md section 5).
@Suite(.timeLimit(.minutes(1))) struct ScreenSocketTests {
    private let studio: DeviceIdentity
    private let phone: DeviceIdentity
    private let tablet: DeviceIdentity
    private let mac: ScreenWorld
    private var views: FakeRemoteViewOpener { mac.views }

    init() throws {
        studio = try DeviceIdentity.inMemory()
        phone = try DeviceIdentity.inMemory()
        tablet = try DeviceIdentity.inMemory()
        mac = ScreenWorld([phone, tablet])
    }

    // The worker's end of a view.
    private final class Worker: Sendable {
        let socket: ViewSocket
        private let state = Mutex((links: [ScreenLink](), hasEnded: false))
        private let reads: Bool

        init(_ handle: FileHandle, reads: Bool = true) {
            self.reads = reads
            socket = ViewSocket(handle)
            Task { [socket, weak self] in
                for await data in socket.messages {
                    guard let self, let link = try? ScreenLink.decode(data) else { return }
                    state.withLock { $0.links.append(link) }
                    if self.reads, case .received(let message, _) = link { put(.read(UInt32(message.count))) }
                }
                self?.state.withLock { $0.hasEnded = true }
            }
        }

        var links: [ScreenLink] { state.withLock { $0.links } }
        var hasEnded: Bool { state.withLock { $0.hasEnded } }
        var messages: [(data: Data, at: UInt64)] {
            links.compactMap { if case .received(let data, let at) = $0 { (data, at) } else { nil } }
        }
        var roundTrips: [UInt64] { links.compactMap { if case .roundTrip(let time) = $0 { time } else { nil } } }

        func put(_ link: ScreenLink) { _ = socket.write(link.encoded) }
    }

    private func listen(
        lifetime: Duration = RemoteSockets.lifetime, timing: ScreenSocket.Timing = ScreenSocket.Timing(),
        channel: @escaping @Sendable (FileHandle) -> any ViewChannel = {
            ViewSocket($0)
        }
    ) async throws -> RemoteAPIListener {
        let sockets = RemoteSockets(screens: mac, lifetime: lifetime, timing: timing, channel: channel)
        let listener = try await RemoteAPIListener(
            port: 0, identity: studio, state: ScreenWorld.state([phone, tablet]), service: mac,
            api: RemoteAPI(service: mac, operations: RemoteOperations(service: mac, sockets: sockets)),
            sockets: sockets)
        try await mac.isServing()
        return listener
    }

    private func ticket(_ listener: RemoteAPIListener, as identity: DeviceIdentity) async throws -> String {
        let client = RemoteAPIClient(listener.port, as: identity)
        client.send("POST /v1/machines/build-01/views HTTP/1.1\r\nHost: studio\r\nContent-Length: 0\r\n\r\n")
        let answer = try #require(try await client.answer())
        #expect(answer.status == 201)
        let body = try #require(try JSONSerialization.jsonObject(with: answer.body) as? [String: Any])
        #expect(body["protocol"] as? String == ScreenWire.subprotocol)
        return try #require(body["path"] as? String)
    }

    private func opened(
        _ listener: RemoteAPIListener, answersPings: Bool = true, reads: Bool = true
    ) async throws -> (ScreenSocketClient, Worker) {
        let path = try await ticket(listener, as: phone)
        let worker = Worker(try #require(views.workers.last), reads: reads)
        let client = ScreenSocketClient(listener.port, path, as: phone, answersPings: answersPings)
        try await eventually { client.isReady && worker.links.first == .opened }
        return (client, worker)
    }

    private static func upgrade(_ path: String) -> String {
        "GET \(path) HTTP/1.1\r\nHost: studio\r\nConnection: Upgrade\r\nUpgrade: websocket\r\n"
            + "Sec-WebSocket-Version: 13\r\nSec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\n"
            + "Sec-WebSocket-Protocol: \(ScreenWire.subprotocol)\r\n\r\n"
    }

    // MARK: - Tickets

    @Test(arguments: [
        "Upgrade: h2c\r\nConnection: Upgrade, HTTP2-Settings", "Upgrade: websocket\r\nConnection: Upgrade",
        "Upgrade: websocket",
    ]) func aRequestThatAsksForMoreGetsItsAnswer(_ fields: String) async throws {
        let listener = try await listen()
        let client = RemoteAPIClient(listener.port, as: phone)
        client.send("GET /hello HTTP/1.1\r\nHost: studio\r\n\(fields)\r\n\r\n")
        let answer = try #require(try await client.answer())
        #expect(answer.status == 200 && answer.fields["connection"] == "close")
        await listener.close()
    }

    @Test(arguments: ["Sec-WebSocket-Version: 13", "Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==", "Host: studio"])
    func aBrokenHandshakeLeavesTheTicketGood(_ field: String) async throws {
        let listener = try await listen()
        let path = try await ticket(listener, as: phone)
        let client = RemoteAPIClient(listener.port, as: phone)
        let broken = field == "Host: studio" ? field + "\r\nContent-Length: 1" : ""
        client.send(
            Self.upgrade(path).replacing(field + "\r\n", with: broken.isEmpty ? "" : broken + "\r\n")
                + (broken.isEmpty ? "" : "a"))
        #expect(try await client.answer()?.status == 426)
        let viewer = ScreenSocketClient(listener.port, path, as: phone)
        try await eventually { viewer.isReady }
        await listener.close()
    }

    @Test func aTicketIsGoodOnceAndForItsDeviceAlone() async throws {
        let listener = try await listen()
        let path = try await ticket(listener, as: phone)
        #expect(views.screens.map(\.machine) == ["build-01"])
        let worker = Worker(try #require(views.workers.last))

        let stranger = RemoteAPIClient(listener.port, as: tablet)
        stranger.send(Self.upgrade(path))
        let refused = try #require(try await stranger.answer())
        #expect(refused.status == 404 && refused.problem == "noSuchTicket")
        // A plain request doesn't use the ticket up.
        #expect(try await RemoteAPIClient(listener.port, as: phone).get(path)?.status == 426)

        let client = ScreenSocketClient(listener.port, path, as: phone)
        try await eventually { client.isReady && worker.links.first == .opened }
        let again = RemoteAPIClient(listener.port, as: phone)
        again.send(Self.upgrade(path))
        #expect(try await again.answer()?.problem == "noSuchTicket")
        await listener.close()
        try await eventually { client.close == .goingAway && worker.hasEnded }
    }

    @Test func aTicketNobodyUsesGivesTheViewBack() async throws {
        let listener = try await listen(lifetime: .milliseconds(100))
        let path = try await ticket(listener, as: phone)
        let worker = Worker(try #require(views.workers.last))
        try await eventually { worker.hasEnded }
        #expect(try await RemoteAPIClient(listener.port, as: phone).get(path)?.status == 404)
        await listener.close()
    }

    @Test func aRemovedDevicesTicketGivesTheViewBackAtOnce() async throws {
        let listener = try await listen()
        let path = try await ticket(listener, as: phone)
        let worker = Worker(try #require(views.workers.last))
        listener.update(ScreenWorld.state([phone, tablet], sequence: 2))
        #expect(!worker.socket.isClosed)
        listener.update(ScreenWorld.state([], removed: [phone, tablet], sequence: 3))
        #expect(worker.socket.isClosed)
        #expect(try await RemoteAPIClient(listener.port, as: phone).get(path)?.status == 401)
        await listener.close()
    }

    @Test func aDeviceRemovedWhileItsViewOpensGetsNoTicket() async throws {
        let device = RemoteAPIListenerTests.device(phone)
        try await mac.devices.access.serve()
        let run = try await mac.devices.access.run("openView", of: "build-01", by: device.id)
        let made = Mutex<RemoteSockets?>(nil)
        var opener = mac
        opener.opened = { made.withLock { $0 }?.update(paired: []) }
        let sockets = RemoteSockets(screens: opener) { ViewSocket($0) }
        made.withLock { $0 = sockets }
        defer { made.withLock { $0 = nil } }
        sockets.update(paired: [device.id])
        await #expect(throws: CancellationError.self) {
            _ = try await sockets.screen(of: "build-01", for: device.id, run: run)
        }
        let worker = Worker(try #require(views.workers.last))
        try await eventually { worker.hasEnded }
    }

    // Removed after its ticket was taken and before the socket is up: nothing would tell it any more.
    @Test func aConnectionWhoseDeviceIsGoneTakesNoSocket() throws {
        let key = try #require(DeviceTLSKey(spki: phone.spki))
        let connections = RemoteConnections(
            RemoteAdmission(ScreenWorld.state([phone]).api), limits: RemoteConnections.Limits(), now: { .now })
        let channel = EmbeddedChannel()
        connections.open(channel, from: "192.168.1.30")
        #expect(connections.identify(channel, as: key))
        #expect(connections.whenRemoved(channel) {})
        connections.update { $0.follow(ScreenWorld.state([], removed: [phone]).api) }
        #expect(!connections.whenRemoved(channel) {})
    }

    @Test func aScreenIsInTheTrailAsItsDevices() async throws {
        let listener = try await listen()
        _ = try await ticket(listener, as: phone)
        let call = try #require(mac.devices.audit.calls.last { $0.call.op == "openView" })
        #expect(call.call.machine == AuditMachine(name: "build-01"))
        #expect(call.by.session == RemoteAPIListenerTests.device(phone).id.rawValue)
        await listener.close()
    }

    @Test func askingAgainGivesTheViewBeforeBack() async throws {
        let listener = try await listen()
        _ = try await ticket(listener, as: phone)
        let first = Worker(try #require(views.workers.last))
        let path = try await ticket(listener, as: phone)
        try await eventually { first.hasEnded }
        #expect(try await RemoteAPIClient(listener.port, as: phone).get(path)?.status == 426)
        await listener.close()
    }

    @Test(arguments: [
        (RemoteViewReason.notRunning, "machineNotRunning"), (.noDisplay, "noDisplay"), (.tooManyViews, "tooManyViews"),
    ])
    func aRefusedViewSaysWhy(_ reason: RemoteViewReason, _ code: String) async throws {
        views.refuse(with: .remoteViewUnavailable(machine: "build-01", reason: reason))
        let listener = try await listen()
        let client = RemoteAPIClient(listener.port, as: phone)
        client.send("POST /v1/machines/build-01/views HTTP/1.1\r\nHost: studio\r\nContent-Length: 0\r\n\r\n")
        let answer = try #require(try await client.answer())
        #expect(answer.status == 409 && answer.problem == code)
        await listener.close()
    }

    // MARK: - Messages

    @Test func messagesGoThroughAsTheyAreAndSayWhenTheyCame() async throws {
        let listener = try await listen()
        let (client, worker) = try await opened(listener)
        let before = clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW)
        let sent = (0..<200).map { Data([0x45, UInt8($0), 1, 2]) }
        for message in sent { client.send(message) }
        try await eventually { worker.messages.count == 200 }
        #expect(worker.messages.map(\.data) == sent)
        #expect(worker.messages.allSatisfy { $0.at > before && $0.at < clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW) })

        let frame = Data([0x03]) + Data((0..<3_000_000).map { UInt8(truncatingIfNeeded: $0 / 7) })
        // The socket takes no more than it has room for.
        var rest = ScreenLink.send(frame).encoded
        while !rest.isEmpty {
            rest = Data(rest.dropFirst(try #require(worker.socket.write(rest))))
            try await Task.sleep(for: .milliseconds(1))
        }
        worker.put(.send(Data([0x07, 9])))
        try await eventually { client.received == [frame, Data([0x07, 9])] }
        await listener.close()
    }

    // While pictures go, twice a second: the pacer's idea of the path comes from it.
    @Test func thePathsLengthIsMeasured() async throws {
        let listener = try await listen()
        let (client, worker) = try await opened(listener)
        try await eventually { worker.roundTrips.count == 1 }
        try await Task.sleep(for: .milliseconds(1100))
        #expect(worker.roundTrips.count == 1, "a still screen costs no pings")
        for _ in 0..<12 {
            worker.put(.send(Data([0x03, 0])))
            try await Task.sleep(for: .milliseconds(100))
        }
        try await eventually { worker.roundTrips.count >= 3 }
        #expect(worker.roundTrips.allSatisfy { $0 > 0 && $0 < 2_000_000_000 })
        client.cancel()
        try await eventually { worker.hasEnded }
        await listener.close()
    }

    // MARK: - The end

    // The worker's socket is closed by then, whatever the phone still sends.
    @Test func aRemovedDeviceIsOutBeforeItIsTold() async throws {
        let listener = try await listen()
        let (client, worker) = try await opened(listener)
        client.send(Data([0x45, 1]))
        try await eventually { worker.messages.count == 1 }
        listener.update(ScreenWorld.state([], removed: [phone, tablet], sequence: 2))
        #expect(worker.socket.isClosed)
        try await eventually { client.close == .deviceRemoved && worker.hasEnded }
        await listener.close()
    }

    // Its messages end well before the call returns.
    private final class SlowToClose: ViewChannel {
        private let socket: ViewSocket

        init(_ socket: ViewSocket) { self.socket = socket }

        var messages: AsyncStream<Data> { socket.messages }
        var isClosed: Bool { socket.isClosed }
        func write(_ bytes: Data) -> Int? { socket.write(bytes) }
        func whenWritable(_ run: @escaping @Sendable () -> Void) { socket.whenWritable(run) }

        func close() {
            socket.close()
            usleep(50_000)
        }
    }

    @Test func theViewerIsToldTheReasonAndNotThatTheWorkersSocketClosed() async throws {
        let listener = try await listen { SlowToClose(ViewSocket($0)) }
        let (client, worker) = try await opened(listener)
        listener.update(ScreenWorld.state([], removed: [phone, tablet], sequence: 2))
        try await eventually { client.closeCode != nil && worker.hasEnded }
        #expect(client.close == .deviceRemoved)
        await listener.close()
    }

    @Test func theWorkersEndIsTheViewers() async throws {
        let listener = try await listen()
        let (client, worker) = try await opened(listener)
        worker.put(.end(ScreenClose.inputTooLate.rawValue))
        try await eventually { client.close == .inputTooLate }
        try await eventually { worker.hasEnded }

        let (second, died) = try await opened(listener)
        died.socket.close()
        try await eventually { second.close == .machineStopped }
        await listener.close()
    }

    @Test func whatTheViewerSendsToAWorkerThatWentIsNoFaultOfTheViewer() throws {
        let channel = EmbeddedChannel()
        channel.connect(to: try SocketAddress(ipAddress: "127.0.0.1", port: 1), promise: nil)
        let worker = FakeViewChannel()
        let socket = ScreenSocket(channel: channel, worker: worker)
        try channel.pipeline.syncOperations.addHandler(ScreenSocketHandler(socket))
        worker.viewerLeavesUnread()
        try channel.writeInbound(WebSocketFrame(fin: true, opcode: .binary, data: ByteBuffer(bytes: [0x45, 1])))
        while let frame = try channel.readOutbound(as: WebSocketFrame.self) { #expect(frame.opcode == .ping) }
        socket.end(.machineStopped)
        var close = try #require(try channel.readOutbound(as: WebSocketFrame.self))
        #expect(close.data.readInteger() == ScreenClose.machineStopped.rawValue)
        channel.embeddedEventLoop.advanceTime(by: .seconds(2))
    }

    @Test func aViewerThatClosesEndsTheWorkersSide() async throws {
        let listener = try await listen()
        let (client, worker) = try await opened(listener)
        client.cancel()
        try await eventually { worker.hasEnded }
        try await eventually { listener.connections.count == 0 }
        await listener.close()
    }

    @Test func aSilentViewerIsGone() async throws {
        var timing = ScreenSocket.Timing()
        timing.silence = .milliseconds(600)
        let listener = try await listen(timing: timing)
        let (client, worker) = try await opened(listener, answersPings: false)
        try await eventually { client.close == .silent && worker.hasEnded }
        await listener.close()
    }

    // MARK: - A hostile device

    enum Hostile: String, CaseIterable {
        case text, tooLong, unread
    }

    @Test(arguments: Hostile.allCases) func aBrokenRuleEndsTheSocket(_ hostile: Hostile) async throws {
        let listener = try await listen()
        let (client, worker) = try await opened(listener, reads: hostile != .unread)
        switch hostile {
        case .text: client.send(Data("hello".utf8), .text)
        case .tooLong: client.send(Data(count: ScreenWire.largestToHost + 1))
        // A worker that hangs, and a viewer that goes on.
        case .unread: for _ in 0..<100 { client.send(Data([0x45]) + Data(count: 1023)) }
        }
        try await eventually { client.closeCode == ScreenClose.malformed.rawValue && worker.hasEnded }
        await listener.close()
    }

    @Test func whatComesAfterABrokenFrameDoesNotCutTheCloseOff() async throws {
        let channel = EmbeddedChannel()
        channel.connect(to: try SocketAddress(ipAddress: "127.0.0.1", port: 1), promise: nil)
        let worker = FakeViewChannel()
        try channel.pipeline.syncOperations.addHandler(
            ScreenSocketHandler(ScreenSocket(channel: channel, worker: worker)))
        channel.pipeline.fireErrorCaught(NIOWebSocketError.invalidFrameLength)
        channel.pipeline.fireErrorCaught(
            ByteToMessageDecoderError.dataReceivedInErrorState(NIOWebSocketError.invalidFrameLength, ByteBuffer()))
        #expect(channel.isActive && worker.isClosed)
        var close = try #require(try channel.readOutbound(as: WebSocketFrame.self))
        #expect(close.opcode == .connectionClose)
        #expect(close.data.readInteger() == ScreenClose.malformed.rawValue)
        channel.embeddedEventLoop.advanceTime(by: .seconds(2))
        #expect(!channel.isActive, "it doesn't wait for good")
    }

    // The largest clipboard is more than may wait unread, and what comes behind it waits its turn.
    @Test func aLargeClipboardGoesThrough() async throws {
        let listener = try await listen()
        let (client, worker) = try await opened(listener)
        let text = Data([0x49]) + Data(repeating: 0x61, count: 300_000)
        client.send(text)
        for number in 0..<20 { client.send(Data([0x45, UInt8(number)])) }
        try await eventually { worker.messages.count == 21 }
        #expect(worker.messages[0].data == text && worker.messages[20].data == Data([0x45, 19]))
        #expect(client.closeCode == nil)
        await listener.close()
    }
}
