import Foundation
import OSMatesDomain
import Synchronization

// The camera of an Android machine: virtio-media, device ID 48, whose driver is a V4L2 device in the guest and whose
// commands are V4L2's ioctls (github.com/chromeos/virtio-media, README.md and protocol.h, the section names below).
// Android's camera service for virtual machines takes its cameras from this device alone (ADR-0296). It captures Motion
// JPEG in one stream, from the source the USB camera has (ADR-0198). The buffers are the host's, in shared memory
// region 0, which the guest sees whole.
final class VirtioMedia: VirtioPCIFunction, StatefulDevice, @unchecked Sendable {
    static let deviceType: UInt16 = 48
    static let name = "the virtio camera"
    static let card = "OSMates Camera"
    static let queueSizes: [UInt16] = [64, 64]
    static let bar = 2
    static let mostSessions = 16
    static let mostBuffers = 8
    // Room for the largest frame, on pages of any size the guest has.
    static let bufferRoom = 4 << 20
    static let regionSize = mostBuffers * bufferRoom
    static let mostControls = 16
    // A wake for a frame that was not ready comes this much later.
    static let retry = Duration.milliseconds(5)

    enum Queue {
        static let command = 0
        static let event = 1
    }

    // Protocol.
    enum Command: UInt32 {
        case open = 1
        case close = 2
        case ioctl = 3
        case map = 4
        case unmap = 5
    }

    static let bufferEvent: UInt32 = 1
    static let bufferEventSize = 8 + V4L2.bufferSize + V4L2.mostPlanes * V4L2.planeSize

    private struct Buffer {
        // With the device, for a frame.
        var isQueued = false
        var sequence: UInt32 = 0
        // The frame it has; the bytes stay until the buffer has another or is given back.
        var used = 0
        var written = 0
    }

    // Everything below is guarded by `deviceLock`, but for `region`, which guards itself.
    private let source: any CameraFrameSource
    private let now: @Sendable () -> Duration
    private let after: @Sendable (Duration, @escaping @Sendable () -> Void) -> Void
    let pages: AnonymousMemory
    let region: HostVisibleRegion
    private let following = Mutex(())
    private var sessions: Set<UInt32> = []
    private var lastSession: UInt32 = 0
    private var mode = V4L2Mode()
    // The session that has the buffers, as a camera has one user at a time.
    private var owner: UInt32?
    private var buffers: [Buffer] = []
    // The queued buffers, in the order they came.
    private var waiting: [Int] = []
    private var sequence: UInt32 = 0
    private var pacer: FramePacer?
    private var events: [Virtqueue.Chain] = []
    private var wakeAt: Duration?

    private var isStreaming: Bool { pacer != nil }

    // `window` is where the guest places BAR 2 with the buffers; `now` the guest's counter, and `after` runs its work
    // that much later.
    init(
        memory: GuestMemory, source: any CameraFrameSource, window: Range<UInt64>,
        space: HostVisibleRegion.AddressSpace = .hypervisor, now: @escaping @Sendable () -> Duration,
        after: @escaping @Sendable (Duration, @escaping @Sendable () -> Void) -> Void, powerManaged: Bool = false,
        interruptLine: @escaping @Sendable (Bool) -> Void,
        sendMessage: @escaping @Sendable (UInt64, UInt32) -> Void
    ) throws {
        self.source = source
        self.now = now
        self.after = after
        guard let pages = AnonymousMemory(size: Self.regionSize) else {
            throw HypervisorError.unsupported("a camera without memory for its buffers")
        }
        self.pages = pages
        region = HostVisibleRegion(
            size: UInt64(Self.regionSize), window: window, bar: Self.bar, name: "camera's buffers", space: space)
        // Class 04/00: a video device.
        super.init(
            memory: memory, deviceType: Self.deviceType, classCode: 0x04_0000, features: 0,
            queueSizes: Self.queueSizes,
            sharedMemory: [SharedMemoryRegion(id: 0, bar: Self.bar, size: UInt64(Self.regionSize))],
            powerManaged: powerManaged, interruptLine: interruptLine, sendMessage: sendMessage)
        let refusal = Mutex<(any Error)?>(nil)
        region.map(pages.bytes, at: 0, length: UInt64(Self.regionSize)) { error in refusal.withLock { $0 = error } }
        if let error = refusal.withLock({ $0 }) { throw error }
    }

    // MARK: - The region's BAR

    override func configurationWritten(_ value: UInt64, at offset: Int, width: Int) {
        followBAR()
    }

    override func resetDevice() {
        super.resetDevice()
        followBAR()
    }

    private func followBAR() {
        following.withLock { _ in region.place(at: decodedBARs.first { $0.index == Self.bar }?.address) }
    }

    // MARK: - Configuration area

    override func readDeviceSpecific(at offset: UInt64, width: Int) -> UInt64 {
        // VFL_TYPE_VIDEO is 0.
        let card = Array(Self.card.utf8) + [UInt8](repeating: 0, count: 32 - Self.card.utf8.count)
        return Self.read(AML.bytes(V4L2.capabilities) + AML.bytes(UInt32(0)) + card, at: offset, width: width)
    }

    // MARK: - Queues

    override func process(queue index: Int) {
        switch index {
        case Queue.command: takeCommands()
        case Queue.event: takeEvents()
        default: break
        }
    }

    override func driverReady() {
        takeEvents()
        takeCommands()
    }

    override func resetDeviceSpecific() {
        freeBuffers()
        sessions = []
        lastSession = 0
        mode = V4L2Mode()
        events = []
    }

    override func stop() {
        super.stop()
        deviceLock.withLock { endStream() }
    }

    private func takeEvents() {
        guard isDriverReady, !isQuiesced else { return }
        do {
            events += try queues[Queue.event].takeAvailable(from: memory)
        } catch {
            needsReset()
            return
        }
        deliver()
    }

    private func takeCommands() {
        guard isDriverReady, !isQuiesced else { return }
        let chains: [Virtqueue.Chain]
        do {
            chains = try queues[Queue.command].takeAvailable(from: memory)
        } catch {
            needsReset()
            return
        }
        for chain in chains {
            let answer = answer(to: chain)
            let written = answer.withUnsafeBytes { Virtqueue.write($0, into: chain, at: 0, of: memory) }
            complete(chain, written: written, on: Queue.command)
        }
        deliver()
    }

    // MARK: - Commands (Session management)

    // A response header, and what follows it: a failure's stands alone.
    private func answer(to chain: Virtqueue.Chain) -> [UInt8] {
        do {
            return AML.bytes(UInt64(0)) + (try perform(chain))
        } catch {
            return AML.bytes(UInt32((error as? LinuxError ?? .invalid).rawValue)) + AML.bytes(UInt32(0))
        }
    }

    private func perform(_ chain: Virtqueue.Chain) throws -> [UInt8] {
        let head = V4L2Payload(Virtqueue.read(chain, from: memory, at: 0, count: 20))
        guard head.bytes.count >= 8, let command = Command(rawValue: head[0]) else { throw LinuxError.invalid }
        switch command {
        case .open:
            guard sessions.count < Self.mostSessions else { throw LinuxError.tooManyFiles }
            repeat { lastSession &+= 1 } while sessions.contains(lastSession)
            sessions.insert(lastSession)
            return AML.bytes(lastSession) + AML.bytes(UInt32(0))
        case .close:
            sessions.remove(head[8])
            if owner == head[8] { freeBuffers() }
            return []
        case .ioctl:
            guard head.bytes.count >= 16, sessions.contains(head[8]) else { throw LinuxError.invalid }
            guard let request = V4L2.Request(rawValue: head[12]) else { throw LinuxError.unknownRequest }
            let payload = V4L2Payload(Virtqueue.read(chain, from: memory, at: 16, count: request.size))
            guard payload.bytes.count == request.size else { throw LinuxError.invalid }
            switch request {
            case .getControls, .setControls, .tryControls:
                return try controls(payload, of: chain, sets: request != .getControls)
            default:
                let answer = try perform(request, payload, session: head[8])
                return request.answers ? answer.bytes : []
            }
        case .map:
            guard head.bytes.count >= 20, owner == head[8], Int(head[16]) % Self.bufferRoom == 0,
                Int(head[16]) / Self.bufferRoom < buffers.count
            else { throw LinuxError.invalid }
            return AML.bytes(UInt64(head[16])) + AML.bytes(UInt64(mode.size.maxFrameSize))
        case .unmap:
            // The region is there whole, so a mapping the guest ends leaves nothing to undo.
            guard head.bytes.count >= 16, head[12] == 0, Int(head[8]) % Self.bufferRoom == 0,
                Int(head[8]) < Self.regionSize
            else { throw LinuxError.invalid }
            return []
        }
    }

    // MARK: - Ioctls

    private func perform(_ request: V4L2.Request, _ asked: V4L2Payload, session: UInt32) throws -> V4L2Payload {
        var answer = asked
        switch request {
        case .enumerateFormats:
            guard asked[0] == 0, asked[4] == V4L2.capture else { throw LinuxError.invalid }
            answer = V4L2Payload(size: request.size)
            answer[4] = V4L2.capture
            // V4L2_FMT_FLAG_COMPRESSED.
            answer[8] = 1
            answer.set("Motion-JPEG", at: 12, size: 32)
            answer[44] = V4L2.motionJPEG
        case .getFormat:
            guard asked[0] == V4L2.capture else { throw LinuxError.invalid }
            answer = mode.format
        case .setFormat, .tryFormat:
            guard asked[0] == V4L2.capture else { throw LinuxError.invalid }
            let wanted = V4L2Mode(width: asked[8], height: asked[12])
            if request == .setFormat {
                guard owner == nil else { throw LinuxError.busy }
                mode = wanted
            }
            answer = wanted.format
        case .enumerateFrameSizes:
            guard asked[4] == V4L2.motionJPEG, let frame = V4L2.frames.at(asked[0]) else { throw LinuxError.invalid }
            // V4L2_FRMSIZE_TYPE_DISCRETE.
            answer[8] = 1
            answer.set(frame.width, at: 12)
            answer.set(frame.height, at: 16)
        case .enumerateFrameIntervals:
            guard asked[4] == V4L2.motionJPEG,
                let frame = V4L2.frames.first(where: { $0.width == Int(asked[8]) && $0.height == Int(asked[12]) }),
                let interval = frame.intervals.at(asked[0])
            else { throw LinuxError.invalid }
            // V4L2_FRMIVAL_TYPE_DISCRETE.
            answer[16] = 1
            answer[20] = 1
            answer.set(V4L2.rate(interval), at: 24)
        case .getParameters:
            guard asked[0] == V4L2.capture else { throw LinuxError.invalid }
            answer = mode.parameters
        case .setParameters:
            guard asked[0] == V4L2.capture else { throw LinuxError.invalid }
            guard !isStreaming, owner == nil || owner == session else { throw LinuxError.busy }
            mode.setRate(numerator: asked[12], denominator: asked[16])
            answer = mode.parameters
        case .enumerateInputs:
            guard asked[0] == 0 else { throw LinuxError.invalid }
            answer = V4L2Payload(size: request.size)
            answer.set("Camera", at: 4, size: 32)
            // V4L2_INPUT_TYPE_CAMERA.
            answer[36] = 2
        case .getInput:
            answer[0] = 0
        case .setInput:
            guard asked[0] == 0 else { throw LinuxError.invalid }
        case .queryControl, .queryExtendedControl:
            guard V4L2LensControl.isMeant(by: asked[0]) else { throw LinuxError.invalid }
            answer = V4L2LensControl.description(extended: request == .queryExtendedControl)
        case .getControl:
            guard asked[0] == V4L2LensControl.identifier else { throw LinuxError.invalid }
            answer[4] = V4L2LensControl.back
        case .setControl:
            throw asked[0] == V4L2LensControl.identifier ? LinuxError.accessDenied : .invalid
        case .requestBuffers:
            answer = try requestBuffers(asked, session: session)
        case .queryBuffer:
            guard asked[4] == V4L2.capture, buffers.at(asked[0]) != nil else { throw LinuxError.invalid }
            answer = describe(Int(asked[0]))
        case .queueBuffer:
            guard asked[4] == V4L2.capture, asked[60] == V4L2.mapped, let buffer = buffers.at(asked[0]),
                !buffer.isQueued
            else { throw LinuxError.invalid }
            guard owner == session else { throw LinuxError.busy }
            let index = Int(asked[0])
            buffers[index].isQueued = true
            buffers[index].used = 0
            waiting.append(index)
            answer = describe(index)
        case .streamOn:
            guard asked[0] == V4L2.capture, !buffers.isEmpty else { throw LinuxError.invalid }
            guard owner == session else { throw LinuxError.busy }
            if !isStreaming { startStream(reading: true) }
        case .streamOff:
            guard asked[0] == V4L2.capture else { throw LinuxError.invalid }
            guard owner == nil || owner == session else { throw LinuxError.busy }
            endStream()
        case .getControls, .setControls, .tryControls:
            throw LinuxError.invalid
        }
        return answer
    }

    // struct v4l2_requestbuffers. None frees them and ends the stream.
    private func requestBuffers(_ asked: V4L2Payload, session: UInt32) throws -> V4L2Payload {
        guard asked[4] == V4L2.capture, asked[8] == V4L2.mapped else { throw LinuxError.invalid }
        guard owner == nil || owner == session else { throw LinuxError.busy }
        if asked[0] > 0, isStreaming { throw LinuxError.busy }
        freeBuffers()
        let count = Int(min(asked[0], UInt32(Self.mostBuffers)))
        if count > 0 {
            owner = session
            buffers = [Buffer](repeating: Buffer(), count: count)
            sequence = 0
        }
        var answer = V4L2Payload(size: V4L2.Request.requestBuffers.size)
        answer.set(count, at: 0)
        answer[4] = V4L2.capture
        answer[8] = V4L2.mapped
        // V4L2_BUF_CAP_SUPPORTS_MMAP.
        answer[12] = 1
        return answer
    }

    // struct v4l2_ext_controls and its controls after it. The guest's lists of its own memory are never read: the one
    // control is a number.
    private func controls(_ asked: V4L2Payload, of chain: Virtqueue.Chain, sets: Bool) throws -> [UInt8] {
        guard asked[4] <= UInt32(Self.mostControls) else { throw LinuxError.invalid }
        let (first, size) = (16 + asked.bytes.count, 20)
        let count = Int(asked[4])
        var list = V4L2Payload(Virtqueue.read(chain, from: memory, at: first, count: count * size))
        guard list.bytes.count == count * size else { throw LinuxError.invalid }
        for index in 0..<count {
            guard list[index * size] == V4L2LensControl.identifier else { throw LinuxError.invalid }
            guard !sets else { throw LinuxError.accessDenied }
            list[index * size + 12] = V4L2LensControl.back
            list[index * size + 16] = 0
        }
        return asked.bytes + list.bytes
    }

    // struct v4l2_buffer. Without V4L2_BUF_FLAG_TIMESTAMP_MONOTONIC, as the guest's clock is not the host's to know:
    // Android then takes the time the frame came.
    private func describe(_ index: Int) -> V4L2Payload {
        let buffer = buffers[index]
        var payload = V4L2Payload(size: V4L2.bufferSize)
        payload.set(index, at: 0)
        payload[4] = V4L2.capture
        payload.set(buffer.used, at: 8)
        // V4L2_BUF_FLAG_QUEUED; V4L2_FIELD_NONE.
        payload[12] = buffer.isQueued ? 0x2 : 0
        payload[16] = 1
        payload[56] = buffer.sequence
        payload[60] = V4L2.mapped
        payload.set(index * Self.bufferRoom, at: 64)
        payload.set(mode.size.maxFrameSize, at: 72)
        return payload
    }

    // MARK: - The stream

    private func startStream(reading: Bool) {
        pacer = FramePacer(interval: mode.period)
        source.streamStarted(mode.stream, reading: reading)
    }

    private func endStream() {
        waiting = []
        for index in buffers.indices {
            buffers[index].isQueued = false
        }
        wakeAt = nil
        guard isStreaming else { return }
        pacer = nil
        source.streamStopped()
    }

    // The next user of the camera finds no frame of the last one's.
    private func freeBuffers() {
        endStream()
        for (index, buffer) in buffers.enumerated() where buffer.written > 0 {
            memset(room(index), 0, buffer.written)
        }
        buffers = []
        owner = nil
    }

    private func room(_ index: Int) -> UnsafeMutableRawPointer {
        pages.bytes + index * Self.bufferRoom
    }

    // Events (Dequeued buffer events): each frame that is due goes to the buffer that waited longest, once the driver
    // has room for the event that tells it.
    private func deliver() {
        guard isDriverReady, !isQuiesced else { return }
        while let pacer, let index = waiting.first, let event = events.first {
            let time = now()
            guard pacer.isDue(at: time) else {
                if let due = pacer.next { askWake(at: due, now: time) }
                return
            }
            guard event.writableLength >= Self.bufferEventSize, let owner else {
                events.removeFirst()
                complete(event, written: 0, on: Queue.event)
                continue
            }
            guard let frame = source.frame(), !frame.isEmpty, frame.count <= mode.size.maxFrameSize else {
                askWake(at: time + Self.retry, now: time)
                return
            }
            self.pacer?.sent(at: time)
            waiting.removeFirst()
            events.removeFirst()
            frame.copyBytes(to: room(index).assumingMemoryBound(to: UInt8.self), count: frame.count)
            buffers[index] = Buffer(
                sequence: sequence, used: frame.count, written: max(frame.count, buffers[index].written))
            sequence &+= 1
            let planes = [UInt8](repeating: 0, count: V4L2.mostPlanes * V4L2.planeSize)
            let bytes = AML.bytes(Self.bufferEvent) + AML.bytes(owner) + describe(index).bytes + planes
            let written = bytes.withUnsafeBytes { Virtqueue.write($0, into: event, at: 0, of: memory) }
            complete(event, written: written, on: Queue.event)
        }
    }

    // One wake at a time, the soonest.
    private func askWake(at due: Duration, now: Duration) {
        if let wakeAt, wakeAt <= due { return }
        wakeAt = due
        after(max(due - now, .zero)) { [weak self] in
            guard let self else { return }
            self.deviceLock.withLock {
                guard self.wakeAt == due else { return }
                self.wakeAt = nil
                self.deliver()
            }
        }
    }

    // MARK: - Saved state (ADR-0064)

    struct SavedBuffer: Codable, Equatable, Sendable {
        var sequence: UInt32
        // The frame the guest may still read.
        var frame: Data
    }

    struct SavedState: Codable, Equatable, Sendable {
        var transport: TransportState
        var sessions: [UInt32]
        var lastSession: UInt32
        var mode: V4L2Mode
        var owner: UInt32?
        var buffers: [SavedBuffer]
        var waiting: [Int]
        var sequence: UInt32
        var isStreaming: Bool
        var eventHeads: [UInt16]
    }

    func quiesce() {
        quiesceTransport()
    }

    func resume() {
        resumeTransport()
        deviceLock.withLock {
            takeEvents()
            takeCommands()
        }
    }

    func capture() -> DeviceState {
        deviceLock.withLock {
            .media(
                SavedState(
                    transport: capturedTransport(), sessions: sessions.sorted(), lastSession: lastSession, mode: mode,
                    owner: owner,
                    buffers: buffers.enumerated().map { index, buffer in
                        SavedBuffer(sequence: buffer.sequence, frame: Data(bytes: room(index), count: buffer.used))
                    }, waiting: waiting, sequence: sequence, isStreaming: isStreaming, eventHeads: events.map(\.head)))
        }
    }

    // The stream goes on with a new frame, as the camera's own clock starts over.
    func restore(_ saved: DeviceState) throws {
        guard case .media(let saved) = saved else { throw DeviceState.mismatch(Self.name, saved) }
        guard saved.mode.isOffered else { throw DeviceState.invalid(Self.name, "has a size it does not offer") }
        guard saved.sessions.count <= Self.mostSessions, Set(saved.sessions).count == saved.sessions.count,
            saved.owner.map(saved.sessions.contains) ?? true
        else { throw DeviceState.invalid(Self.name, "has sessions it cannot have") }
        let largest = saved.mode.size.maxFrameSize
        guard saved.buffers.count <= Self.mostBuffers, saved.buffers.isEmpty == (saved.owner == nil),
            saved.buffers.allSatisfy({ $0.frame.count <= largest }), Set(saved.waiting).count == saved.waiting.count,
            saved.waiting.allSatisfy({ saved.buffers.indices.contains($0) && saved.buffers[$0].frame.isEmpty }),
            !saved.isStreaming || saved.owner != nil
        else { throw DeviceState.invalid(Self.name, "has buffers it cannot have") }
        try deviceLock.withLock {
            try restoreTransport(saved.transport, device: Self.name)
            guard saved.eventHeads.count <= Int(queues[Queue.event].size) else {
                throw DeviceState.invalid(Self.name, "holds more buffers than its queue")
            }
            do {
                events = try saved.eventHeads.map { try queues[Queue.event].heldChain(from: $0, in: memory) }
            } catch {
                throw DeviceState.invalid(Self.name, "holds a buffer its ring does not describe")
            }
            freeBuffers()
            sessions = Set(saved.sessions)
            lastSession = saved.lastSession
            mode = saved.mode
            owner = saved.owner
            buffers = saved.buffers.map {
                Buffer(sequence: $0.sequence, used: $0.frame.count, written: $0.frame.count)
            }
            for (index, buffer) in saved.buffers.enumerated() {
                buffer.frame.copyBytes(to: room(index).assumingMemoryBound(to: UInt8.self), count: buffer.frame.count)
            }
            waiting = saved.waiting
            for index in waiting {
                buffers[index].isQueued = true
            }
            sequence = saved.sequence
            if saved.isStreaming { startStream(reading: false) }
        }
        followBAR()
    }
}

extension Array {
    fileprivate func at(_ index: UInt32) -> Element? {
        index < UInt32(count) ? self[Int(index)] : nil
    }
}
