import Foundation
import OSMatesDomain
import OSMatesTesting
import Synchronization
import Testing

@testable import OSMatesHypervisor

// The test plays Linux's virtio_snd and the guest's clock, and a script the Mac's sound: nothing is played or recorded
// for real (VIRTIO 1.3, 5.14, ADR-0295).
@Suite(.timeLimit(.minutes(1))) final class VirtioSoundTests {
    typealias Queue = VirtioSound.Queue
    typealias Request = VirtioSound.Request

    let driver = VirtioDriver()
    let scripted = ScriptedSoundHost()
    let clock = MachineSoundTests.Clock()
    let guestTime = MachineSoundTests.Clock()
    var device: VirtioSound!

    init() {
        // The level at which the Mac's output asks for 48 frames a packet.
        scripted.state.withLock { $0.buffered = Int(RingLevelLoop.target) }
        device = makeDevice()
        driver.attach(device)
    }

    deinit {
        device.stop()
    }

    func makeDevice(microphone: Bool = false, schedules: Bool = false) -> VirtioSound {
        let (sender, clock, guestTime) = (driver.interruptSender, clock, guestTime)
        let sound = MachineSound(
            settings: SoundSettings(muted: false, microphone: microphone), host: scripted.host, report: { _ in },
            now: { clock.now.withLock { $0 } }, perform: { $0() })
        return VirtioSound(
            memory: driver.memory, sound: sound, guestClock: { guestTime.now.withLock { $0 } },
            schedules: schedules, interruptLine: sender.line, sendMessage: sender.message)
    }

    func start(microphone: Bool = false) {
        if microphone {
            scripted.state.withLock { $0.access = .granted }
            device.stop()
            device = makeDevice(microphone: true)
            driver.attach(device)
        }
        driver.clearRings(of: 4)
        driver.start(features: VirtioPCIFunction.version1, queueSizes: [64, 64, 256, 256])
    }

    func words(_ values: UInt32...) -> [UInt8] { values.flatMap { AML.bytes($0) } }

    // The answer's words, or nil for a chain that came back with nothing.
    @discardableResult
    func ask(_ request: [UInt8], room: Int = 4) -> [UInt8] {
        let answer = driver.room(max(room, 1))
        driver.post(
            on: Queue.control, readable: request.isEmpty ? [] : [driver.buffer(request)],
            writable: room == 0 ? [] : [VirtioDriver.Buffer(address: answer.address, length: room)])
        driver.notify(Queue.control)
        let used = driver.used(on: Queue.control)
        #expect(used.count == 1, "every request is answered at once")
        return driver.read(answer, count: used.first?.written ?? 0)
    }

    func status(_ request: [UInt8]) -> VirtioSound.Status? {
        let answer = ask(request)
        guard answer.count == 4 else { return nil }
        return VirtioSound.Status(
            rawValue: answer.enumerated().reduce(0) { $0 | UInt32($1.element) << (8 * $1.offset) })
    }

    func parameters(
        stream: UInt32, buffer: UInt32 = 4 * 1920, period: UInt32 = 1920, features: UInt32 = 0, channels: UInt8 = 2,
        format: UInt8 = 5, rate: UInt8 = 7
    ) -> [UInt8] {
        words(Request.setParameters, stream, buffer, period, features) + [channels, format, rate, 0]
    }

    func prepare(
        _ stream: UInt32, buffer: UInt32 = 4 * 1920, period: UInt32 = 1920, channels: UInt8 = 2, rate: UInt8 = 7
    ) {
        #expect(
            status(parameters(stream: stream, buffer: buffer, period: period, channels: channels, rate: rate)) == .ok)
        #expect(status(words(Request.prepare, stream)) == .ok)
    }

    func play(_ samples: [Int16], stream: UInt32 = 0, notify: Bool = true) {
        let bytes = samples.flatMap { AML.bytes(UInt16(bitPattern: $0)) }
        driver.post(
            on: Queue.transmit, readable: [driver.buffer(words(stream)), driver.buffer(bytes)],
            writable: [driver.room(8)])
        if notify { driver.notify(Queue.transmit) }
    }

    func giveRoom(_ bytes: Int) {
        driver.post(
            on: Queue.receive, readable: [driver.buffer(words(1))], writable: [driver.room(bytes), driver.room(8)])
        driver.notify(Queue.receive)
    }

    // The status of each buffer that came back, and the bytes the device says it wrote.
    func returned(on queue: Int) -> [(status: VirtioSound.Status?, written: Int)] {
        driver.used(on: queue).map { head, written in
            let bytes = driver.buffers(ofChain: head, on: queue).last.map { driver.read($0) } ?? []
            let code = bytes.prefix(4).enumerated().reduce(UInt32(0)) { $0 | UInt32($1.element) << (8 * $1.offset) }
            return (VirtioSound.Status(rawValue: code), written)
        }
    }

    // The guest's time passes a millisecond at a time, as the scheduler's thread serves it.
    func pass(_ milliseconds: Int) {
        for _ in 0..<milliseconds {
            guestTime.advance(.milliseconds(1))
            clock.advance(.milliseconds(1))
            device.service()
        }
    }

    var played: [Int16] { scripted.state.withLock { $0.played } }

    static func ramp(_ frames: Int, from start: Int = 1) -> [Int16] {
        (start..<start + frames).flatMap { [Int16($0), Int16(-$0)] }
    }

    // MARK: - What the device has

    @Test func describesItself() {
        start()
        #expect(device.readConfiguration(at: 0, width: 4) == 0x1059_1AF4, "virtio-snd, non-transitional")
        #expect(device.readConfiguration(at: 0x08, width: 4) >> 8 == 0x04_0100, "multimedia audio device")
        #expect(driver.offeredFeatures & 0xFF_FFFF == 0, "no control elements")
        #expect((0..<5).map { driver.configuration($0 * 4, width: 4) } == [0, 2, 4, 0, 0])
    }

    @Test func tellsItsStreams() {
        start()
        let answer = ask(words(Request.streamInfo, 0, 2, 32), room: 4 + 64)
        let rates: UInt64 = 0b1111_1110
        func stream(_ direction: UInt8) -> [UInt8] {
            words(0, 0) + AML.bytes(UInt64(1 << 5)) + AML.bytes(rates) + [direction, 1, 2, 0, 0, 0, 0, 0]
        }
        #expect(answer == words(0x8000) + stream(0) + stream(1))
        #expect(ask(words(Request.streamInfo, 1, 1, 32), room: 36) == words(0x8000) + stream(1))
        #expect(
            ask(words(Request.streamInfo, 1, 1, 8), room: 12) == words(0x8000) + stream(1).prefix(8), "an older driver")
        #expect(
            ask(words(Request.streamInfo, 0, 1, 40), room: 44) == words(0x8000) + stream(0)
                + [UInt8](repeating: 0, count: 8), "a newer one")
    }

    @Test func tellsItsChannelMaps() {
        start()
        let answer = ask(words(Request.channelMapInfo, 0, 4, 24), room: 4 + 96)
        func map(_ direction: UInt8, _ positions: [UInt8]) -> [UInt8] {
            words(0) + [direction, UInt8(positions.count)] + positions
                + [UInt8](repeating: 0, count: 18 - positions.count)
        }
        #expect(answer == words(0x8000) + map(0, [2]) + map(0, [3, 4]) + map(1, [2]) + map(1, [3, 4]))
    }

    @Test func hasNoJacks() {
        start()
        #expect(status(words(Request.jackInfo, 0, 0, 24)) == .ok)
        #expect(status(words(Request.jackInfo, 0, 1, 24)) == .badMessage)
        #expect(status(words(Request.jackRemap, 0, 1, 1)) == .unsupported)
    }

    @Test func refusesQueriesPastItsItems() {
        start()
        for request in [
            words(Request.streamInfo, 2, 1, 32), words(Request.streamInfo, 0, 3, 32),
            words(Request.streamInfo, .max, 2, 32), words(Request.streamInfo, 1, .max, 32),
            words(Request.streamInfo, 0, 2, 0), words(Request.streamInfo, 0, 2, .max),
            // The answer has room for its status alone.
            words(Request.streamInfo, 0, 2, 32), words(Request.streamInfo, 0, 2), words(Request.streamInfo),
        ] {
            #expect(status(request) == .badMessage, "\(request)")
        }
        #expect(ask(words(Request.streamInfo, 0, 1, 4096), room: 8192) == words(0x8002))
    }

    @Test func refusesRequestsItDoesNotKnow() {
        start()
        for code: UInt32 in [0, 3, 0x106, 0x201, 0x300, 0x306, 0x8000, .max] {
            #expect(status(words(code, 0, 0)) == .unsupported, "\(code)")
        }
        #expect(status([]) == .badMessage)
        #expect(status([1, 0]) == .badMessage)
        #expect(ask(words(Request.streamInfo, 0, 1, 32), room: 0) == [])
        #expect(ask(words(Request.streamInfo, 0, 1, 32), room: 3) == [])
    }

    // MARK: - A stream's life (5.14.6.6.1)

    @Test func takesTheParametersItOffers() {
        start()
        for stream: UInt32 in 0...1 {
            for rate: UInt8 in 1...7 {
                for channels: UInt8 in 1...2 {
                    prepare(stream, channels: channels, rate: rate)
                }
            }
        }
    }

    @Test func refusesOtherParameters() {
        start()
        let wrong: [([UInt8], VirtioSound.Status)] = [
            (parameters(stream: 2), .badMessage), (parameters(stream: 0, buffer: 1000, period: 999), .badMessage),
            (parameters(stream: 0, period: 0), .badMessage), (parameters(stream: 0, buffer: 0), .badMessage),
            (parameters(stream: 0, features: 1), .unsupported), (parameters(stream: 0, channels: 0), .unsupported),
            (parameters(stream: 0, channels: 3), .unsupported), (parameters(stream: 0, format: 17), .unsupported),
            (parameters(stream: 0, rate: 0), .unsupported), (parameters(stream: 0, rate: 10), .unsupported),
            (Array(parameters(stream: 0).dropLast()), .badMessage),
        ]
        for (request, expected) in wrong {
            #expect(status(request) == expected, "\(request)")
        }
        #expect(status(words(Request.prepare, 0)) == .badMessage, "no parameters were set")
    }

    @Test func followsTheLifeCycle() {
        start()
        func expect(_ code: UInt32, _ expected: VirtioSound.Status, line: Int = #line) {
            #expect(status(words(code, 0)) == expected, "line \(line)")
        }
        for code in [Request.prepare, Request.start, Request.stop, Request.release] { expect(code, .badMessage) }
        #expect(status(parameters(stream: 0)) == .ok)
        for code in [Request.start, Request.stop, Request.release] { expect(code, .badMessage) }
        expect(Request.prepare, .ok)
        expect(Request.prepare, .ok)
        expect(Request.stop, .badMessage)
        expect(Request.release, .ok)
        expect(Request.start, .badMessage)
        expect(Request.prepare, .ok)
        expect(Request.start, .ok)
        for code in [Request.start, Request.prepare, Request.release] { expect(code, .badMessage) }
        #expect(status(parameters(stream: 0)) == .badMessage)
        expect(Request.stop, .ok)
        expect(Request.start, .ok)
        expect(Request.stop, .ok)
        expect(Request.prepare, .ok)
        #expect(status(parameters(stream: 0)) == .ok)
        #expect(status(words(Request.prepare, 2)) == .badMessage)
        #expect(status(words(Request.prepare)) == .badMessage)
    }

    // MARK: - Playback

    @Test func playsAtTheGuestsPace() {
        start()
        prepare(0)
        let samples = Self.ramp(1440)
        for period in 0..<3 {
            play(Array(samples[period * 960..<(period + 1) * 960]))
        }
        pass(20)
        #expect(played == [] && returned(on: Queue.transmit).isEmpty, "nothing plays before the start")
        #expect(status(words(Request.start, 0)) == .ok)
        pass(9)
        #expect(returned(on: Queue.transmit).isEmpty, "the buffer isn't consumed yet")
        #expect(played == Array(samples.prefix(2 * 9 * 48)))
        pass(1)
        let first = returned(on: Queue.transmit)
        #expect(first.map(\.status) == [.ok] && first.map(\.written) == [8])
        pass(20)
        #expect(played == samples)
    }

    // The Mac's output asks for a little more as its ring empties.
    @Test func followsTheMacsOutput() {
        start()
        prepare(0, buffer: 1 << 20, period: 1 << 18)
        play([Int16](repeating: 100, count: 1 << 17))
        #expect(status(words(Request.start, 0)) == .ok)
        pass(1)
        scripted.state.withLock { $0.buffered = 0 }
        pass(200)
        #expect(played.count / 2 > 201 * 48)
    }

    @Test func convertsAnotherRateAndOneChannel() {
        start()
        prepare(0, buffer: 64000, period: 16000, channels: 1, rate: 3)
        play([Int16](repeating: 8000, count: 8000))
        #expect(status(words(Request.start, 0)) == .ok)
        pass(200)
        #expect((8800...9700).contains(played.count / 2), "16 kHz comes out at 48 kHz: \(played.count / 2)")
        #expect(played.suffix(100).allSatisfy { abs(Int($0) - 8000) < 40 })
    }

    // Linux tells a whole ring that came back from one that never moved by nothing but its last buffer.
    @Test func holdsTheRingsLastBuffer() {
        start()
        prepare(0)
        play(Self.ramp(480))
        play(Self.ramp(480))
        #expect(status(words(Request.start, 0)) == .ok)
        pass(100)
        #expect(returned(on: Queue.transmit).count == 1)
        play(Self.ramp(480))
        pass(1)
        #expect(returned(on: Queue.transmit).count == 1, "the next one lets it go")
        pass(1200)
        #expect(returned(on: Queue.transmit).count == 1, "and so does a second")
    }

    @Test func aRingOfOneBufferIsNotHeld() {
        start()
        prepare(0, buffer: 1920, period: 1920)
        play(Self.ramp(480))
        #expect(status(words(Request.start, 0)) == .ok)
        pass(10)
        #expect(returned(on: Queue.transmit).count == 1)
    }

    // 5.14.6.6.5.1: every buffer is back before the release is answered, one the device never took too.
    @Test func aReleaseGivesEverythingBack() {
        start()
        prepare(0)
        play(Self.ramp(480))
        play(Self.ramp(480))
        #expect(status(words(Request.start, 0)) == .ok)
        pass(5)
        #expect(status(words(Request.stop, 0)) == .ok)
        pass(50)
        #expect(returned(on: Queue.transmit).isEmpty)
        play(Self.ramp(480), notify: false)
        #expect(status(words(Request.release, 0)) == .ok)
        #expect(returned(on: Queue.transmit).map(\.status) == [.ok, .ok, .ok])
        play(Self.ramp(480))
        #expect(returned(on: Queue.transmit).map(\.status) == [.failed], "the stream is released")
    }

    @Test func refusesBuffersThatAreNotFrames() {
        start()
        play(Self.ramp(1))
        #expect(returned(on: Queue.transmit).map(\.status) == [.failed], "a stream without parameters")
        prepare(0)
        let (header, frames, status) = (words(0), [UInt8](repeating: 1, count: 8), 8)
        let chains: [(readable: [[UInt8]], writable: [Int])] = [
            ([words(1), frames], [status]), ([words(9), frames], [status]), ([header], [status]),
            ([[0, 0]], [status]), ([header, [1, 2, 3]], [status]), ([header, frames], [16, status]), ([], [status]),
        ]
        for (readable, writable) in chains {
            driver.post(
                on: Queue.transmit, readable: readable.map(driver.buffer), writable: writable.map(driver.room))
            driver.notify(Queue.transmit)
            #expect(returned(on: Queue.transmit).map(\.status) == [.failed], "\(readable), \(writable)")
        }
        driver.post(on: Queue.transmit, readable: [driver.buffer(header + frames)], writable: [driver.room(7)])
        driver.notify(Queue.transmit)
        #expect(driver.used(on: Queue.transmit).map(\.written) == [0], "no room for a status")
    }

    @Test func aLateServiceMakesUpForALittle() {
        start()
        prepare(0, buffer: 1 << 20, period: 1 << 18)
        play([Int16](repeating: 100, count: 1 << 17))
        #expect(status(words(Request.start, 0)) == .ok)
        pass(1)
        guestTime.advance(.milliseconds(500))
        device.service()
        #expect(played.count / 2 <= (2 + VirtioSound.mostLate) * 49)
        let before = played.count
        device.service()
        #expect(played.count == before, "time hasn't passed")
    }

    @Test func aLoopingChainNeedsAReset() {
        start()
        prepare(0)
        for queue in [Queue.transmit, Queue.receive, Queue.control] {
            start()
            let head = driver.post(on: queue, readable: [driver.buffer(words(0))])
            let entry = VirtioDriver.base + UInt64(queue) * 0x8000 + UInt64(head) * 16
            driver.memory.store(UInt16(1), at: entry + 12)
            driver.memory.store(head, at: entry + 14)
            driver.notify(queue)
            #expect(driver.common(0x14, width: 1) & UInt64(VirtioPCIFunction.needsReset) != 0, "queue \(queue)")
        }
        start()
        prepare(0)
    }

    @Test func aResetMidStreamForgetsIt() {
        start()
        prepare(0)
        play(Self.ramp(480))
        #expect(status(words(Request.start, 0)) == .ok)
        pass(2)
        let before = played.count
        start()
        pass(20)
        #expect(played.count == before)
        #expect(driver.usedIndex(on: Queue.transmit) == 0, "nothing reaches the rings of before")
        #expect(status(words(Request.start, 0)) == .badMessage)
        prepare(0)
    }

    @Test func aStopWritesNoMore() {
        start()
        prepare(0)
        play(Self.ramp(480))
        #expect(status(words(Request.start, 0)) == .ok)
        device.stop()
        pass(100)
        #expect(played == [] && driver.used(on: Queue.transmit).isEmpty)
    }

    // MARK: - Capture

    @Test func recordsSilenceWithTheMicrophoneOff() {
        start()
        prepare(1, buffer: 7680, period: 1920)
        for _ in 0..<4 { giveRoom(1920) }
        #expect(status(words(Request.start, 1)) == .ok)
        pass(9)
        #expect(returned(on: Queue.receive).isEmpty, "the buffer isn't full")
        pass(2)
        let used = driver.used(on: Queue.receive)
        #expect(used.map(\.written) == [1928])
        let frames = used.first.map { driver.read(driver.buffers(ofChain: $0.head, on: Queue.receive)[1]) } ?? []
        #expect(frames.count == 1920 && frames.allSatisfy { $0 == 0 })
        #expect(
            scripted.state.withLock { ($0.requests, $0.inputAttempts) } == (0, 0), "the Mac's microphone stays closed")
    }

    @Test func recordsTheMicrophoneOnBothChannels() {
        start(microphone: true)
        prepare(1, buffer: 7680, period: 1920)
        for _ in 0..<4 { giveRoom(1920) }
        scripted.state.withLock { $0.microphone = (0..<4800).map { Int16($0) + 1 } }
        #expect(scripted.state.withLock { $0.inputs } == 0, "opened by the stream's start alone")
        #expect(status(words(Request.start, 1)) == .ok)
        pass(25)
        #expect(scripted.state.withLock { $0.inputs } == 1)
        let bytes = driver.used(on: Queue.receive).flatMap { head, _ in
            driver.read(driver.buffers(ofChain: head, on: Queue.receive)[1])
        }
        let samples = stride(from: 0, to: bytes.count, by: 2).map {
            Int16(bitPattern: UInt16(bytes[$0]) | UInt16(bytes[$0 + 1]) << 8)
        }
        let heard = samples.filter { $0 != 0 }
        #expect(!heard.isEmpty && heard.count.isMultiple(of: 2))
        #expect(stride(from: 0, to: heard.count, by: 2).allSatisfy { heard[$0] == heard[$0 + 1] })
        #expect(heard.first == 1 && heard.last == Int16(heard.count / 2), "in order and none lost")
    }

    @Test func recordsAtALowRate() {
        start()
        prepare(1, buffer: 2560, period: 640, channels: 1, rate: 3)
        for _ in 0..<4 { giveRoom(640) }
        #expect(status(words(Request.start, 1)) == .ok)
        pass(65)
        #expect((2...3).contains(returned(on: Queue.receive).count), "20 ms of 16 kHz a buffer")
    }

    @Test func aStoppedCaptureGivesBackWhatItHas() {
        start()
        prepare(1, buffer: 7680, period: 1920)
        giveRoom(1920)
        #expect(status(words(Request.start, 1)) == .ok)
        pass(3)
        #expect(status(words(Request.stop, 1)) == .ok)
        #expect(status(words(Request.release, 1)) == .ok)
        let back = returned(on: Queue.receive)
        #expect(back.map(\.status) == [.ok] && back.map(\.written) == [3 * 192 + 8])
    }

    @Test func keepsLittleOfWhatNoBufferTook() throws {
        start()
        prepare(1, buffer: 1920 * 256, period: 1920)
        #expect(status(words(Request.start, 1)) == .ok)
        pass(500)
        giveRoom(1920 * 4)
        pass(1)
        #expect(status(words(Request.stop, 1)) == .ok)
        #expect(status(words(Request.release, 1)) == .ok)
        let written = try #require(returned(on: Queue.receive).first).written
        #expect(written <= VirtioSound.mostRecorded + 2 * 200 + 8)
    }

    // MARK: - Saved state

    @Test func aRestoreGoesOnMidBuffer() throws {
        start()
        prepare(0)
        prepare(1, channels: 1)
        let samples = Self.ramp(960)
        play(Array(samples.prefix(960)))
        play(Array(samples.suffix(960)))
        giveRoom(1920)
        #expect(status(words(Request.start, 0)) == .ok)
        pass(4)
        device.quiesce()
        pass(4)
        #expect(played.count == 2 * 4 * 48, "a held machine plays nothing")
        let saved = device.capture()
        let restored = makeDevice()
        try restored.restore(saved)
        #expect(restored.capture() == saved)
        device.stop()
        device = restored
        driver.takeUp(restored)
        guestTime.now.withLock { $0 = .milliseconds(1) }
        restored.resume()
        // The first service sets the time the packets count from.
        restored.service()
        pass(16)
        #expect(played == samples)
        #expect(returned(on: Queue.transmit).count == 1)
        #expect(status(words(Request.stop, 0)) == .ok)
        #expect(status(words(Request.release, 1)) == .ok)
        #expect(returned(on: Queue.receive).map(\.written) == [8])
    }

    @Test func takesWhatWaitedThroughASave() {
        start()
        prepare(0)
        device.quiesce()
        play(Self.ramp(480))
        driver.post(on: Queue.control, readable: [driver.buffer(words(Request.start, 0))], writable: [driver.room(4)])
        driver.notify(Queue.control)
        #expect(driver.used(on: Queue.control).isEmpty)
        device.resume()
        #expect(driver.used(on: Queue.control).map(\.written) == [4])
        pass(10)
        #expect(played == Self.ramp(480))
    }

    @Test func refusesStatesNoDriverLeaves() {
        start()
        prepare(0)
        play(Self.ramp(480))
        device.quiesce()
        guard case .sound(let good) = device.capture() else {
            Issue.record("not a sound device's state")
            return
        }
        #expect(good.streams[0].transfers.count == 1)
        let changes: [(String, (inout VirtioSound.SavedState) -> Void)] = [
            ("one stream", { $0.streams.removeLast() }),
            ("no parameters", { $0.streams[0].parameters = nil }),
            ("parameters of an idle stream", { $0.streams[1].parameters = $0.streams[0].parameters }),
            ("a rate no stream has", { $0.streams[0].parameters?.rate = 99 }),
            ("no channel", { $0.streams[0].parameters?.channels = 0 }),
            ("a period that isn't a part", { $0.streams[0].parameters?.periodBytes = 7 }),
            ("buffers of a stream that takes none", { $0.streams[0].life = .set }),
            ("a buffer outside the ring", { $0.streams[0].transfers[0].head = 9999 }),
            ("more than the buffer", { $0.streams[0].transfers[0].moved = 1 << 20 }),
            ("less than nothing", { $0.streams[0].transfers[0].moved = -4 }),
            ("a part of a frame", { $0.streams[0].transfers[0].moved = 3 }),
            (
                "too many buffers",
                { $0.streams[0].transfers = Array(repeating: $0.streams[0].transfers[0], count: 257) }
            ),
        ]
        for (name, change) in changes {
            var saved = good
            change(&saved)
            let other = makeDevice()
            #expect(throws: HypervisorError.self, "\(name)") { try other.restore(.sound(saved)) }
            other.stop()
        }
        let other = makeDevice()
        #expect(throws: HypervisorError.self) { try other.restore(.stateless) }
        other.stop()
    }

    // The device's own thread, on a clock that runs. The device isn't the suite's, whose end would wait for a stop.
    @Test func itsThreadPlaysAndEnds() async throws {
        let sender = driver.interruptSender
        let sound = MachineSound(
            settings: SoundSettings(muted: false, microphone: false), host: scripted.host, report: { _ in },
            perform: { $0() })
        let threaded = VirtioSound(
            memory: driver.memory, sound: sound, guestClock: { MachineSound.uptime() }, interruptLine: sender.line,
            sendMessage: sender.message)
        driver.attach(threaded)
        start()
        prepare(0)
        play(Self.ramp(480))
        #expect(status(words(Request.start, 0)) == .ok)
        let limit = ContinuousClock.now + .seconds(10)
        while played.count < 960, .now < limit { try? await Task.sleep(for: .milliseconds(2)) }
        #expect(played == Self.ramp(480))
        for time in 1...2 {
            guard IsochronousSchedulerTests.returns({ threaded.stop() }) else {
                Issue.record("stop \(time) did not return")
                // Its thread may still read the guest's memory.
                _ = Unmanaged.passRetained(driver)
                return
            }
        }
    }
}

@Suite struct SoundConverterTests {
    @Test func keepsEqualFrames() throws {
        let stereo = SoundConverter.Format(rate: 48_000, channels: 2)
        let same = try #require(SoundConverter(from: stereo, to: stereo))
        #expect(same.convert([1, 2, 3, 4]) == [1, 2, 3, 4])
        #expect(SoundConverter.mix([1, 2], from: 1, to: 2) == [1, 1, 2, 2])
        #expect(SoundConverter.mix([.max, .max, -3, 5, 7], from: 2, to: 1) == [.max, 1])
        #expect(SoundConverter.mix([], from: 2, to: 1) == [])
    }

    @Test(arguments: [8000, 11025, 16000, 22050, 32000, 44100]) func keepsTheLength(rate: Int) throws {
        let (guest, mac) = (
            SoundConverter.Format(rate: rate, channels: 2), SoundConverter.Format(rate: 48_000, channels: 2)
        )
        for (from, to) in [(guest, mac), (mac, guest)] {
            let converter = try #require(SoundConverter(from: from, to: to))
            var frames = 0
            for _ in 0..<1000 {
                frames += converter.convert([Int16](repeating: 0, count: from.rate / 1000 * 2)).count / 2
            }
            let expected = from.rate / 1000 * 1000 * to.rate / from.rate
            #expect(abs(frames - expected) < to.rate / 50, "\(from) to \(to): \(frames)")
        }
    }
}
