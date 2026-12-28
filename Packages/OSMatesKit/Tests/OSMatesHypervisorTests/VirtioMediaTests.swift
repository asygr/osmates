import Foundation
import OSMatesDomain
import OSMatesTesting
import Synchronization
import Testing

@testable import OSMatesHypervisor

// The test plays Linux's virtio-media driver and Android's camera service, with a source of made-up frames and a clock
// of its own (ADR-0296).
@Suite(.timeLimit(.minutes(1))) final class VirtioMediaTests {
    typealias Queue = VirtioMedia.Queue
    typealias Request = V4L2.Request

    static let window = MemoryMap.pciMemoryWindow

    let driver = VirtioDriver(memorySize: 8 << 20)
    let source = USBVideoDeviceTests.Source()
    let timeline = USBVideoDeviceTests.Timeline()
    let space = RecordedAddressSpace()
    var device: VirtioMedia!

    init() throws {
        device = try makeDevice()
        driver.attach(device)
        driver.start(features: VirtioPCIFunction.version1, queueSizes: VirtioMedia.queueSizes)
        source.state.withLock { $0.frame = Data([0xFF, 0xD8, 1, 2, 3, 0xFF, 0xD9]) }
    }

    deinit {
        device.stop()
    }

    func makeDevice() throws -> VirtioMedia {
        let (sender, timeline) = (driver.interruptSender, timeline)
        return try VirtioMedia(
            memory: driver.memory, source: source, window: Self.window, space: space.space, now: { timeline.now },
            after: { timeline.after($0, $1) }, interruptLine: sender.line, sendMessage: sender.message)
    }

    // The answer as the driver finds it, or nil for a chain that came back with nothing.
    @discardableResult
    func ask(_ request: [UInt8], room: Int) -> V4L2Payload {
        let answer = driver.room(max(room, 1))
        driver.post(
            on: Queue.command, readable: request.isEmpty ? [] : [driver.buffer(request)],
            writable: room == 0 ? [] : [VirtioDriver.Buffer(address: answer.address, length: room)])
        driver.notify(Queue.command)
        let used = driver.used(on: Queue.command)
        #expect(used.count == 1, "every command is answered at once")
        return V4L2Payload(driver.read(answer, count: used.first?.written ?? 0))
    }

    func words(_ values: UInt32...) -> [UInt8] { values.flatMap { AML.bytes($0) } }

    func open() -> UInt32 {
        let answer = ask(words(1, 0), room: 16)
        #expect(answer[0] == 0 && answer.bytes.count == 16)
        return answer[8]
    }

    // The error, and the structure that follows the header of a success.
    func ioctl(
        _ request: UInt32, _ payload: V4L2Payload, session: UInt32
    ) -> (error: UInt32, answer: V4L2Payload) {
        let answer = ask(words(3, 0, session, request) + payload.bytes, room: 8 + payload.bytes.count)
        return (answer[0], V4L2Payload(Array(answer.bytes.dropFirst(8))))
    }

    func ioctl(
        _ request: Request, session: UInt32, _ fields: [Int: UInt32] = [:]
    ) -> (error: UInt32, answer: V4L2Payload) {
        var payload = V4L2Payload(size: request.size)
        for (offset, value) in fields { payload[offset] = value }
        return ioctl(request.rawValue, payload, session: session)
    }

    func postEvents(_ count: Int, room: Int = VirtioMedia.bufferEventSize) -> [VirtioDriver.Buffer] {
        let events = (0..<count).map { _ in driver.room(room) }
        for event in events { driver.post(on: Queue.event, writable: [event]) }
        driver.notify(Queue.event)
        return events
    }

    // A session at 640x480 with its buffers queued and its stream on, as the camera service starts one.
    func stream(buffers: Int = 4) -> UInt32 {
        let session = open()
        #expect(ioctl(.setFormat, session: session, [0: 1, 8: 640, 12: 480, 16: V4L2.motionJPEG]).error == 0)
        let answer = ioctl(.requestBuffers, session: session, [0: UInt32(buffers), 4: 1, 8: 1])
        #expect(answer.error == 0 && answer.answer[0] == UInt32(buffers))
        for index in 0..<buffers {
            #expect(ioctl(.queueBuffer, session: session, [0: UInt32(index), 4: 1, 60: 1]).error == 0)
        }
        #expect(ioctl(.streamOn, session: session, [0: 1]).error == 0)
        return session
    }

    func frame(_ index: Int, count: Int) -> [UInt8] {
        [UInt8](UnsafeRawBufferPointer(start: device.pages.bytes + index * VirtioMedia.bufferRoom, count: count))
    }

    // MARK: - What the device is

    @Test func theConfigurationNamesACaptureDevice() {
        #expect(device.readConfiguration(at: 0x02, width: 2) == 0x1040 + 48)
        #expect(driver.configuration(0, width: 4) == 0x0420_0001)
        #expect(driver.configuration(4, width: 4) == 0)
        let card = (0..<32).map { UInt8(driver.configuration(8 + UInt64($0), width: 1)) }
        #expect(String(decoding: card.prefix { $0 != 0 }, as: UTF8.self) == "OSMates Camera")
        #expect(driver.offeredFeatures & 0xFFFF == 0)
    }

    // The buffers reach the guest where it puts BAR 2, and leave with it.
    @Test func theBuffersFollowTheirBAR() {
        let address = Self.window.lowerBound
        device.writeConfiguration(0, at: 0x04, width: 2)
        device.writeConfiguration(address & 0xFFFF_FFFF, at: 0x18, width: 4)
        device.writeConfiguration(address >> 32, at: 0x1C, width: 4)
        #expect(device.region.guestAddress == nil)
        device.writeConfiguration(0b10, at: 0x04, width: 2)
        #expect(device.region.guestAddress == address)
        device.writeConfiguration(0, at: 0x04, width: 2)
        #expect(device.region.guestAddress == nil)
    }

    // MARK: - What the camera service asks

    @Test func itOffersMotionJPEGAtTheCamerasSizes() {
        let session = open()
        let format = ioctl(.enumerateFormats, session: session, [4: 1])
        #expect(format.error == 0 && format.answer[44] == V4L2.motionJPEG && format.answer[8] == 1)
        #expect(ioctl(.enumerateFormats, session: session, [0: 1, 4: 1]).error == LinuxError.invalid.rawValue)
        var sizes: [[UInt32]] = []
        for index in 0..<16 as Range<UInt32> {
            let size = ioctl(.enumerateFrameSizes, session: session, [0: index, 4: V4L2.motionJPEG])
            guard size.error == 0 else {
                #expect(size.error == LinuxError.invalid.rawValue)
                break
            }
            #expect(size.answer[8] == 1)
            sizes.append([size.answer[12], size.answer[16]])
        }
        #expect(sizes == [[1280, 720], [1920, 1080], [640, 480], [640, 360]])
        for size in sizes {
            let rates = (0..<3 as Range<UInt32>).compactMap { index -> UInt32? in
                let fields: [Int: UInt32] = [0: index, 4: V4L2.motionJPEG, 8: size[0], 12: size[1]]
                let rate = ioctl(.enumerateFrameIntervals, session: session, fields)
                return rate.error == 0 ? rate.answer[24] / rate.answer[20] : nil
            }
            #expect(rates == [30, 15])
        }
    }

    @Test func aFormatIsTheNearestItHas() {
        let session = open()
        #expect(ioctl(.getFormat, session: session, [0: 1]).answer[8] == 1280)
        let tried = ioctl(.tryFormat, session: session, [0: 1, 8: 1900, 12: 1000, 16: 0x3231_564E])
        #expect(tried.answer[8] == 1920 && tried.answer[12] == 1080 && tried.answer[16] == V4L2.motionJPEG)
        #expect(ioctl(.getFormat, session: session, [0: 1]).answer[8] == 1280, "trying a format sets nothing")
        let set = ioctl(.setFormat, session: session, [0: 1, 8: 640, 12: 480])
        #expect(set.answer[8] == 640 && set.answer[28] <= 3 * 640 * 480)
        #expect(ioctl(.getFormat, session: session, [0: 1]).answer[12] == 480)
        #expect(ioctl(.setFormat, session: session, [0: 1, 8: .max, 12: .max]).answer[8] == 1920)
        #expect(ioctl(.getFormat, session: session, [0: 9]).error == LinuxError.invalid.rawValue)
        let rate = ioctl(.setParameters, session: session, [0: 1, 12: 1, 16: 10])
        #expect(rate.answer[12] == 1 && rate.answer[16] == 15)
    }

    // The service walks the controls until it is told there are no more, and has no camera without this one.
    @Test func theLensLooksAwayFromThePerson() {
        let session = open()
        for request in [Request.queryControl, .queryExtendedControl] {
            let first = ioctl(request, session: session, [0: 0x8000_0000])
            #expect(first.error == 0)
            let name = first.answer.bytes[8..<40].prefix { $0 != 0 }
            #expect(String(decoding: name, as: UTF8.self) == "LENS_FACING")
            let next = ioctl(request, session: session, [0: first.answer[0] | 0x8000_0000])
            #expect(next.error == LinuxError.invalid.rawValue)
        }
        var payload = V4L2Payload(size: Request.getControls.size + 20)
        payload[4] = 1
        payload[32] = V4L2LensControl.identifier
        let answer = ioctl(Request.getControls.rawValue, payload, session: session)
        #expect(answer.error == 0 && answer.answer[44] == 1 && answer.answer[48] == 0)
        #expect(
            ioctl(Request.setControls.rawValue, payload, session: session).error == LinuxError.accessDenied.rawValue)
        payload[4] = 2
        #expect(ioctl(Request.getControls.rawValue, payload, session: session).error == LinuxError.invalid.rawValue)
        payload[4] = .max
        #expect(ioctl(Request.getControls.rawValue, payload, session: session).error == LinuxError.invalid.rawValue)
    }

    // The kernel answers these itself, and the rest is not this camera's.
    @Test func anUnknownRequestIsNoTeletype() {
        let session = open()
        for request in [0, 17, 89, 94, .max] as [UInt32] {
            let answer = ioctl(request, V4L2Payload(size: 8), session: session)
            #expect(answer.error == LinuxError.unknownRequest.rawValue && answer.answer.bytes.isEmpty)
        }
    }

    // MARK: - Frames

    @Test func framesComeAtTheStreamsRate() throws {
        let events = postEvents(16)
        let session = stream()
        #expect(source.state.withLock { $0.streams.map(\.width) } == [640])
        var seen: [UInt32] = []
        for step in 0..<4 {
            timeline.advance(to: .milliseconds(34 * step))
            for (head, written) in driver.used(on: Queue.event) {
                #expect(written == VirtioMedia.bufferEventSize)
                let buffer = try #require(driver.buffers(ofChain: head, on: Queue.event).first)
                let event = V4L2Payload(driver.read(buffer))
                #expect(event[0] == 1 && event[4] == session)
                #expect(event[8 + 8] == 7, "the frame's bytes")
                #expect(event[8 + 12] == 0, "neither queued nor stamped with a clock")
                #expect(event[8 + 56] == UInt32(seen.count), "its place in the stream")
                seen.append(event[8])
            }
        }
        #expect(events.count == 16)
        #expect(seen == [0, 1, 2, 3], "one buffer an interval, in the order they were queued")
        #expect(frame(0, count: 7) == [0xFF, 0xD8, 1, 2, 3, 0xFF, 0xD9])
        // Nothing more until a buffer comes back.
        timeline.advance(to: .seconds(1))
        #expect(driver.used(on: Queue.event).isEmpty)
        #expect(ioctl(.queueBuffer, session: session, [0: 2, 4: 1, 60: 1]).error == 0)
        #expect(driver.used(on: Queue.event).count == 1)
    }

    @Test func aFrameWaitsForAnEvent() {
        _ = stream()
        timeline.advance(to: .milliseconds(100))
        #expect(source.state.withLock { $0.reads } == 0)
        _ = postEvents(1, room: 64)
        #expect(driver.used(on: Queue.event).map(\.written) == [0], "one too short goes back empty")
        _ = postEvents(1)
        #expect(driver.used(on: Queue.event).map(\.written) == [VirtioMedia.bufferEventSize])
    }

    @Test func aFrameThatIsNotReadyIsAskedForAgain() {
        source.state.withLock { $0.frame = nil }
        _ = postEvents(4)
        _ = stream()
        #expect(driver.used(on: Queue.event).isEmpty)
        #expect(timeline.wakes == [VirtioMedia.retry])
        source.state.withLock { $0.frame = Data(count: 640 * 480 * 2 + 1) }
        timeline.advance(to: .milliseconds(5))
        #expect(driver.used(on: Queue.event).isEmpty, "a frame larger than its buffer is no frame")
        source.state.withLock { $0.frame = Data([1]) }
        timeline.advance(to: .milliseconds(10))
        #expect(driver.used(on: Queue.event).count == 1)
    }

    @Test func endingTheStreamLetsTheCameraGo() throws {
        _ = postEvents(8)
        let session = stream()
        #expect(ioctl(.streamOff, session: session, [0: 1]).error == 0)
        #expect(source.state.withLock { $0.stops } == 1)
        #expect(ioctl(.queryBuffer, session: session, [0: 1, 4: 1]).answer[12] == 0, "no buffer stays queued")
        #expect(ioctl(.requestBuffers, session: session, [0: 0, 4: 1, 8: 1]).error == 0)
        #expect(frame(0, count: 7) == [UInt8](repeating: 0, count: 7), "the next user finds no old frame")
        let again = stream()
        #expect(ask(words(2, 0, again, 0), room: 0).bytes.isEmpty)
        #expect(source.state.withLock { $0.stops } == 2, "closing ends the stream too")
        #expect(ioctl(.getFormat, session: again, [0: 1]).error == LinuxError.invalid.rawValue)
    }

    @Test func oneSessionHasTheCamera() {
        let first = stream()
        let second = open()
        #expect(first != second)
        #expect(ioctl(.getFormat, session: second, [0: 1]).error == 0)
        let busy = LinuxError.busy.rawValue
        #expect(ioctl(.setFormat, session: second, [0: 1, 8: 640, 12: 480]).error == busy)
        #expect(ioctl(.setParameters, session: second, [0: 1]).error == busy)
        #expect(ioctl(.requestBuffers, session: second, [0: 4, 4: 1, 8: 1]).error == busy)
        #expect(ioctl(.streamOn, session: second, [0: 1]).error == busy)
        #expect(ioctl(.streamOff, session: second, [0: 1]).error == busy)
        ask(words(2, 0, second, 0), room: 0)
        #expect(source.state.withLock { $0.stops } == 0, "the other's close leaves the stream alone")
        #expect(ask(words(4, 0, second, 1, 0), room: 24)[0] == LinuxError.invalid.rawValue)
        for _ in 1..<VirtioMedia.mostSessions { _ = open() }
        #expect(ask(words(1, 0), room: 16)[0] == LinuxError.tooManyFiles.rawValue)
    }

    @Test func aBufferIsMappedWhereItLies() {
        let session = stream(buffers: 2)
        let buffer = ioctl(.queryBuffer, session: session, [0: 1, 4: 1]).answer
        #expect(buffer[64] == UInt32(VirtioMedia.bufferRoom) && buffer[72] == 640 * 480 * 2)
        let mapped = ask(words(4, 0, session, 1, buffer[64]), room: 24)
        #expect(mapped[0] == 0 && mapped[8] == buffer[64] && mapped[16] == buffer[72])
        #expect(ask(words(5, 0, mapped[8], 0), room: 8).bytes == words(0, 0))
        let invalid = LinuxError.invalid.rawValue
        for offset in [1, 2 * UInt32(VirtioMedia.bufferRoom), .max] {
            #expect(ask(words(4, 0, session, 1, offset), room: 24)[0] == invalid)
        }
        #expect(ask(words(5, 0, 0, 1), room: 8)[0] == invalid)
    }

    // MARK: - What a guest should not send

    @Test func aMalformedCommandGetsAnError() {
        let session = open()
        let invalid = LinuxError.invalid.rawValue
        #expect(ask([], room: 8)[0] == invalid)
        #expect(ask([1, 0, 0], room: 8)[0] == invalid)
        #expect(ask(words(9, 0), room: 8)[0] == invalid)
        #expect(ask(words(3, 0, session), room: 8)[0] == invalid)
        #expect(ask(words(3, 0, session, 5) + [UInt8](repeating: 0, count: 207), room: 216)[0] == invalid)
        #expect(ask(words(3, 0, session + 1, 38, 0), room: 12)[0] == invalid)
        for (request, fields) in [
            (Request.queueBuffer, [0: 0, 4: 1, 60: 1]), (.queryBuffer, [4: 1]), (.streamOn, [0: 1]),
            (.requestBuffers, [0: 1, 4: 9, 8: 1]), (.requestBuffers, [0: 1, 4: 1, 8: 2]), (.setInput, [0: 1]),
            (.enumerateInputs, [0: 1]), (.getControl, [0: 7]),
        ] as [(Request, [Int: UInt32])] {
            #expect(ioctl(request, session: session, fields).error == invalid, "\(request)")
        }
        #expect(ioctl(.requestBuffers, session: session, [0: .max, 4: 1, 8: 1]).answer[0] == 8)
        #expect(ioctl(.queueBuffer, session: session, [0: 8, 4: 1, 60: 1]).error == invalid)
        #expect(ioctl(.queueBuffer, session: session, [0: 0, 4: 1, 60: 1]).error == 0)
        #expect(ioctl(.queueBuffer, session: session, [0: 0, 4: 1, 60: 1]).error == invalid, "queued twice")
        #expect(ask(words(1, 0), room: 3).bytes.count == 3, "no more than the room it has")
    }

    // MARK: - Saved state

    func moved(_ state: DeviceState) throws {
        let restored = try makeDevice()
        try restored.restore(state)
        device.stop()
        device = restored
        driver.takeUp(restored)
    }

    @Test func aStreamGoesOnInARestoredMachine() throws {
        _ = postEvents(8)
        let session = stream()
        #expect(driver.used(on: Queue.event).count == 1)
        device.quiesce()
        let saved = device.capture()
        source.state.withLock { $0.frame = Data([9, 9]) }
        try moved(saved)
        #expect(device.capture() == saved)
        #expect(frame(0, count: 7) == [0xFF, 0xD8, 1, 2, 3, 0xFF, 0xD9], "the frame the guest still reads")
        #expect(driver.used(on: Queue.event).isEmpty)
        device.resume()
        #expect(driver.used(on: Queue.event).count == 1)
        #expect(frame(1, count: 2) == [9, 9])
        #expect(ioctl(.streamOff, session: session, [0: 1]).error == 0)
    }

    @Test func aStateItCannotHaveIsRefused() throws {
        _ = postEvents(2)
        _ = stream()
        device.quiesce()
        guard case .media(let state) = device.capture() else { throw HypervisorError.unsupported("no state") }
        for change in [
            { $0.mode.frame = 9 }, { $0.mode.interval = -1 }, { $0.owner = 99 }, { $0.owner = nil },
            { $0.sessions = [1, 1] }, { $0.sessions = Array(1...17) }, { $0.waiting = [7] },
            { $0.waiting = [1, 1] }, { $0.waiting = [0] },
            { $0.buffers = Array(repeating: $0.buffers[1], count: 9) },
            { $0.buffers[0].frame = Data(count: 640 * 480 * 2 + 1) },
            { $0.eventHeads = Array(repeating: 0, count: 65) },
        ] as [(inout VirtioMedia.SavedState) -> Void] {
            var changed = state
            change(&changed)
            let other = try makeDevice()
            #expect(throws: HypervisorError.self) { try other.restore(.media(changed)) }
            other.stop()
        }
        let other = try makeDevice()
        #expect(throws: HypervisorError.self) { try other.restore(.stateless) }
        other.stop()
    }

    @Test func aResetEndsEverything() {
        _ = postEvents(4)
        let session = stream()
        driver.setCommon(0x14, 0, width: 1)
        #expect(source.state.withLock { $0.stops } == 1)
        guard case .media(let state) = device.capture() else {
            Issue.record("another device's state")
            return
        }
        #expect(state.sessions.isEmpty && state.buffers.isEmpty && state.eventHeads.isEmpty && session == 1)
    }
}
