import Darwin
import Foundation
import OSMatesApplication
import OSMatesDomain
import OSMatesExpectations
import OSMatesPlatform
import OSMatesScreenWire
import OSMatesTesting
import OSMatesVideo
import Synchronization
import Testing

@testable import OSMatesScreen

// The worker's side of a viewer's WebSocket over a real socket pair, with a made machine.
@Suite(.timeLimit(.minutes(1))) struct ScreenSessionTests {
    // Stands for the process with the WebSocket, and for the viewer behind it.
    private final class Peer: Sendable {
        let socket: ViewSocket
        // The runner keeps it in the product.
        private let session: ScreenSession
        private let answered = Mutex(0)
        private let state = Mutex((links: [ScreenLink](), hasEnded: false))

        init(_ handle: FileHandle, of session: ScreenSession) {
            self.session = session
            socket = ViewSocket(handle, largest: ScreenLink.maximumPayload)
            Task { [socket, weak self] in
                for await data in socket.messages {
                    guard let link = try? ScreenLink.decode(data) else { continue }
                    self?.state.withLock { $0.links.append(link) }
                }
                self?.state.withLock { $0.hasEnded = true }
            }
        }

        var messages: [HostMessage] {
            state.withLock { $0.links }.compactMap { link in
                if case .send(let data) = link { try? HostMessage.decode(data) } else { nil }
            }
        }
        var marks: [UInt32] { messages.compactMap { if case .mark(let number) = $0 { number } else { nil } } }
        var doneThrough: UInt32 {
            messages.compactMap { if case .inputDone(let through) = $0 { through } else { nil } }.last ?? 0
        }
        var statuses: [Bool] {
            messages.compactMap { if case .status(_, let takesInput) = $0 { takesInput } else { nil } }
        }
        var frames: [VideoFrame] { messages.compactMap { if case .frame(let frame) = $0 { frame } else { nil } } }
        var sounds: Int { messages.count { if case .sound = $0 { true } else { false } } }
        var readBytes: Int {
            state.withLock { $0.links }.reduce(0) { if case .read(let count) = $1 { $0 + Int(count) } else { $0 } }
        }
        var close: ScreenClose? {
            state.withLock { $0.links }.compactMap {
                if case .end(let code) = $0 { ScreenClose(rawValue: code) } else { nil }
            }
            .last
        }
        var hasEnded: Bool { state.withLock { $0.hasEnded } }

        func put(_ link: ScreenLink) { _ = socket.write(link.encoded) }

        func send(_ message: ViewerMessage, at nanoseconds: UInt64 = clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW)) throws
        {
            put(.received(try message.encoded(), at: nanoseconds))
        }

        // The viewer's clock is this Mac's.
        func input(_ input: ScreenInput, age: Int64 = 0) throws {
            try send(.input(milliseconds: UInt32(truncatingIfNeeded: ScreenClock.milliseconds - age), input))
        }

        // As a viewer that shows every frame.
        func answerFrames() throws {
            for frame in frames.dropFirst(answered.withLock { $0 }) {
                try send(.frameDone(display: 0, sequence: frame.sequence, isShown: true, heldMicroseconds: 0))
                answered.withLock { $0 += 1 }
            }
        }

        func leave() { socket.close() }
    }

    private let machine = FakeScreenMachine(width: 640, height: 400)
    private let source = DrawnSource()
    private let encoders = FakeEncoders()
    private let sound = FakeSoundFeed()
    private let picture = TestPicture(.pages, width: 640, height: 400)

    private func open() async throws -> (ScreenSession, Peer) {
        let (local, remote) = try SocketPairs.screens()
        let session = ScreenSession(
            UUID(), source: source, sound: sound, channel: local, machine: machine, encoder: encoders.make)
        await session.start()
        return (session, Peer(remote, of: session))
    }

    // The viewer shows the display, and answered the first mark.
    private func viewed(sound: Bool = false) async throws -> (ScreenSession, Peer) {
        let (session, peer) = try await open()
        peer.put(.opened)
        try await eventually { source.isWatched && !peer.marks.isEmpty }
        try peer.send(
            .view(
                ViewRequest(
                    codecs: .h264, frameRate: 60, wantsSound: sound, displays: [.init(id: 0, width: 640, height: 400)]))
        )
        try peer.send(.markSeen(1, milliseconds: UInt32(truncatingIfNeeded: ScreenClock.milliseconds)))
        return (session, peer)
    }

    private func key(_ usage: UInt16, _ isDown: Bool) -> ScreenInput { .key(usage: usage, isDown: isDown) }

    private func pointer(_ buttons: PointerButtons, _ x: Int = 5) -> ScreenInput {
        .pointer(
            display: 0, buttons: buttons, x: ScreenWire.place(ofPixel: x, side: 640),
            y: ScreenWire.place(ofPixel: 5, side: 400))
    }

    // MARK: - Opening

    @Test func nothingIsSaidBeforeTheWebSocketIsUp() async throws {
        let (session, peer) = try await open()
        try await Task.sleep(for: .milliseconds(100))
        #expect(peer.messages.isEmpty && !source.isWatched && machine.opened.isEmpty)
        peer.put(.opened)
        try await eventually { machine.opened.count == 1 }
        let display = ScreenDisplay(id: 0, isPrimary: true, width: 640, height: 400)
        try await eventually {
            peer.messages.prefix(4) == [
                .displays([display]), .pointer(display: 0, slot: ScreenWire.pointerInPicture, x: 0, y: 0),
                .status(picture: 0, takesInput: true), .mark(1),
            ]
        }
        await session.end(.closed)
        try await eventually { peer.close == .done && peer.hasEnded }
        #expect(!source.isWatched)
    }

    @Test func aViewerBeforeTheWebSocketEndsIt() async throws {
        let (_, peer) = try await open()
        try peer.send(.markSeen(1, milliseconds: 0))
        try await eventually { peer.close == .malformed && peer.hasEnded }
        try await eventually { machine.ended == [.malformed] }
    }

    @Test func aPictureGetsToTheViewer() async throws {
        let (session, peer) = try await viewed()
        await source.show(picture, 3)
        try await eventually { !peer.frames.isEmpty }
        #expect(peer.frames[0].isKey && encoders.frames[0].number == 3)
        await session.end(.machineStopped)
        try await eventually { peer.close == .machineStopped }
    }

    // MARK: - Input

    @Test func inputReachesTheMachineInOrder() async throws {
        let (session, peer) = try await viewed()
        let made = (4..<100).flatMap { [key($0, true), key($0, false)] }
        for (index, input) in made.enumerated() {
            try peer.input(input)
            // As a viewer that waits for its answers.
            if index % 32 == 31 { try await eventually { peer.doneThrough == index + 1 } }
        }
        try await eventually { peer.doneThrough == made.count }
        #expect(
            machine.taken
                == made.compactMap { input in
                    guard case .key(let usage, let isDown) = input, let key = KeyboardUsage.key(of: usage) else {
                        return nil
                    }
                    return .action(isDown ? .keyDown(key) : .keyUp(key), on: nil)
                })
        await session.end(.closed)
    }

    // A machine that hung gets the first of what waited and nothing after the viewer has gone, though all of it is
    // already in the worker.
    @Test(arguments: [true, false]) func nothingLandsAfterTheViewerHasGone(_ isRead: Bool) async throws {
        let (session, peer) = try await viewed()
        machine.hold()
        try peer.input(key(4, true))
        try await eventually { machine.waiting == 1 }
        for usage in 5..<30 { try peer.input(key(UInt16(usage), true)) }
        if isRead {
            let sent = 25 * (try ViewerMessage.input(milliseconds: 0, key(4, true)).encoded().count)
            try await eventually { peer.readBytes > sent }
        }
        peer.leave()
        #expect(!session.gate.isOpen, "known at once, whatever waits unread")
        machine.release()
        try await eventually { machine.ended == [.closed] }
        #expect(machine.taken.isEmpty)
    }

    @Test func aStepUnderWayIsRefusedAtTheEnd() async throws {
        let (session, peer) = try await viewed()
        machine.hold()
        try peer.input(key(4, true))
        try await eventually { machine.waiting == 1 }
        await session.end(.notAllowed)
        machine.release()
        try await eventually { peer.close == .deviceRemoved && peer.hasEnded }
        #expect(machine.taken.isEmpty)
    }

    @Test func aMachineThatHangsEndsTheView() async throws {
        let (_, peer) = try await viewed()
        // The oldest input that still counts: it has 8 seconds left at the machine.
        machine.hold()
        try peer.input(key(4, true), age: 2000)
        try await eventually(timeout: .seconds(15)) { peer.close == .inputTooLate }
        try await eventually { machine.ended == [.inputStalled] }
        machine.release()
        try await Task.sleep(for: .milliseconds(50))
        #expect(machine.taken.isEmpty)
    }

    @Test func inputFromTheTunnelIsTooLate() async throws {
        let (_, peer) = try await viewed()
        try await Task.sleep(for: .milliseconds(20))
        try peer.input(.text("rm -r"), age: 4000)
        try await eventually { peer.close == .inputTooLate }
        #expect(machine.taken.isEmpty)
    }

    @Test func anAgentThatTakesTheMachineLetsEverythingGo() async throws {
        let begun = ContinuousClock.now
        let (session, peer) = try await viewed()
        // The Mac takes input for older than it is by as much as the mark's answer took, which is less.
        let doubt = ContinuousClock.now - begun
        try peer.input(key(4, true))
        try peer.input(pointer(.left))
        try await eventually { peer.doneThrough == 2 }
        machine.shown.takesInput = false
        await session.machineChanged()
        let at = DisplayPoint(x: 5, y: 5)
        try await eventually {
            machine.taken.suffix(2) == [.action(.keyUp(.a), on: nil), .action(.buttonUp(.left, at: at), on: nil)]
        }
        try peer.input(key(5, true))
        try await eventually { peer.doneThrough == 3 && peer.statuses.last == false }
        let taken = machine.taken.count
        machine.shown.takesInput = true
        await session.machineChanged()
        try await eventually { peer.statuses.last == true }
        try await Task.sleep(for: doubt + .milliseconds(20))
        try peer.input(key(6, true))
        try await eventually { peer.doneThrough == 4 }
        #expect(machine.taken.dropFirst(taken) == [.action(.keyDown(.c), on: nil)])
        await session.end(.closed)
    }

    // No press lands where the viewer no longer sees what it aimed at.
    @Test func aPressWaitsForThePictureOfTheNewSize() async throws {
        let (session, peer) = try await viewed()
        await source.show(picture, 1)
        try await eventually { !peer.frames.isEmpty }
        try peer.answerFrames()
        let small = TestPicture(.pages, width: 320, height: 200)
        machine.shown = FakeScreenMachine.shown(width: 320, height: 200, epoch: 2)
        await session.machineChanged()
        try await eventually { peer.messages.count { if case .displays = $0 { true } else { false } } == 2 }
        try peer.input(pointer(.left))
        try peer.input(pointer([]))
        try await eventually { peer.doneThrough == 2 }
        #expect(!machine.taken.contains { if case .action(.buttonDown, _) = $0 { true } else { false } })

        await source.show(small, 2)
        try await eventually {
            try peer.answerFrames()
            return encoders.frames.contains { $0.settings.width == 320 } && peer.frames.last?.configuration == 2
        }
        try peer.answerFrames()
        try peer.input(pointer(.left))
        try await eventually { peer.doneThrough == 3 }
        #expect(machine.taken.contains { if case .action(.buttonDown(.left, _), _) = $0 { true } else { false } })
        await session.end(.closed)
    }

    // MARK: - A hostile device

    enum Hostile: String, CaseIterable {
        case notAMessage, shortMessage, unknownMark, inputBeforeAMark, manyInputs, manyTexts, wrongLink, unsentFrame
    }

    @Test(arguments: Hostile.allCases) func aBrokenRuleEndsTheView(_ hostile: Hostile) async throws {
        let (_, peer) = hostile == .inputBeforeAMark ? try await open() : try await viewed()
        let now = clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW)
        switch hostile {
        case .notAMessage: peer.put(.received(Data(), at: now))
        case .shortMessage: peer.put(.received(Data([0x45]), at: now))
        case .unknownMark: try peer.send(.markSeen(9, milliseconds: 0))
        case .inputBeforeAMark:
            peer.put(.opened)
            try peer.input(key(4, true))
        case .manyInputs:
            machine.hold()
            for _ in 0..<200 { try peer.input(key(4, true)) }
        case .manyTexts:
            machine.hold()
            for _ in 0..<20 { try peer.input(.text(String(repeating: "a", count: 1000))) }
        case .wrongLink: peer.put(.end(1000))
        case .unsentFrame:
            try peer.send(.frameDone(display: 0, sequence: 40, isShown: true, heldMicroseconds: 0))
        }
        try await eventually { peer.close == .malformed && peer.hasEnded }
        machine.release()
        try await eventually { machine.ended == [.malformed] }
        #expect(machine.taken.count <= 1)
    }

    // A later version's message is left out, and says nothing against the viewer.
    @Test func aTypeNobodyKnowsIsLeftOut() async throws {
        let (session, peer) = try await viewed()
        peer.put(.received(Data([0x7F, 1, 2, 3]), at: clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW)))
        try peer.input(key(4, true))
        try await eventually { peer.doneThrough == 1 }
        await session.end(.closed)
    }

    // A process with the WebSocket that stops reading holds neither the worker nor its memory, also when it answers for
    // the viewer all the same.
    @Test func aPeerThatStopsReadingEndsTheView() async throws {
        encoders.weigh { _ in 7 << 20 }
        let (local, remote) = try SocketPairs.screens()
        defer { try? remote.close() }
        let session = ScreenSession(
            UUID(), source: source, sound: nil, channel: local, machine: machine, encoder: encoders.make)
        await session.start()
        func put(_ message: ViewerMessage) throws {
            let link = ScreenLink.received(try message.encoded(), at: clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW))
            write(link.encoded)
        }
        func write(_ data: Data) {
            data.withUnsafeBytes { _ = Darwin.write(remote.fileDescriptor, $0.baseAddress, $0.count) }
        }
        write(ScreenLink.opened.encoded)
        try put(
            .view(
                ViewRequest(
                    codecs: .h264, frameRate: 60, wantsSound: false,
                    displays: [.init(id: 0, width: 640, height: 400)])))
        try await eventually { source.isWatched }
        await source.show(picture, 1)
        // The first frame is on its way, and nobody reads on.
        while case let header = try await Self.read(5, from: remote),
            case let length = header.dropFirst().reduce(0, { $0 << 8 | Int($1) }), length < 1 << 20
        {
            _ = try await Self.read(length, from: remote)
        }
        try put(.frameDone(display: 0, sequence: 1, isShown: true, heldMicroseconds: 0))
        #expect(machine.ended.isEmpty)
        await source.show(picture, 2)
        try await eventually { machine.ended == [.inputOverflow] }
    }

    private static func read(_ count: Int, from handle: FileHandle) async throws -> Data {
        var data = Data()
        while data.count < count {
            var bytes = [UInt8](repeating: 0, count: count - data.count)
            let read = recv(handle.fileDescriptor, &bytes, bytes.count, MSG_DONTWAIT)
            if read > 0 {
                data += bytes.prefix(read)
            } else {
                try #require(read < 0 && errno == EAGAIN)
                try await Task.sleep(for: .milliseconds(1))
            }
        }
        return data
    }

    // MARK: - Sound

    @Test func soundIsHeardOnlyByAViewerThatWantsIt() async throws {
        let (session, peer) = try await viewed()
        try await Task.sleep(for: .milliseconds(50))
        #expect(sound.listenerCount == 0)
        await session.end(.closed)

        let (heard, viewer) = try await viewed(sound: true)
        try await eventually { sound.listenerCount == 1 }
        sound.play(SoundSenderTests.tone(seconds: 0.2))
        try await eventually { viewer.sounds >= 9 }
        #expect(peer.sounds == 0)
        await heard.end(.closed)
        #expect(sound.listenerCount == 0)
    }
}
