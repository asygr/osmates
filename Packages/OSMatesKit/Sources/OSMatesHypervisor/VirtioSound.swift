import Foundation
import OSMatesDomain

// VIRTIO 1.3, 5.14, whose section numbers these are: a stereo output and an input over the machine's sound, which asks
// for the Mac's microphone and keeps it closed as for the USB audio device (ADR-0099, ADR-0295). A stream moves a packet
// each millisecond of the guest's time, as many frames as the Mac's output asks for, and a buffer goes back once all of
// it moved (5.14.6.8.1.1, 5.14.6.8.2.1).
final class VirtioSound: VirtioPCIFunction, StatefulDevice, @unchecked Sendable {
    static let controlSize: UInt16 = 64
    static let transferSize: UInt16 = 256
    static let packet = Duration.milliseconds(1)
    // Packets a late service makes up for; the rest of the time is lost, as on a sound card.
    static let mostLate = 20
    // How long a stream's last buffer stays when no other follows it: Linux counts periods by their place in its ring,
    // and a ring that came back whole looks to it like one that never moved.
    static let holdLimit = Duration.seconds(1)
    // Recorded bytes that wait for a buffer: 20 ms at 48 kHz stereo.
    static let mostRecorded = 20 * 192

    enum Queue {
        static let control = 0
        // No event is ever sent: its buffers stay in the ring.
        static let event = 1
        static let transmit = 2
        static let receive = 3
    }

    enum Request {
        static let jackInfo: UInt32 = 0x0001
        static let jackRemap: UInt32 = 0x0002
        static let streamInfo: UInt32 = 0x0100
        static let setParameters: UInt32 = 0x0101
        static let prepare: UInt32 = 0x0102
        static let release: UInt32 = 0x0103
        static let start: UInt32 = 0x0104
        static let stop: UInt32 = 0x0105
        static let channelMapInfo: UInt32 = 0x0200
    }

    enum Status: UInt32 {
        case ok = 0x8000
        case badMessage = 0x8001
        case unsupported = 0x8002
        case failed = 0x8003
    }

    enum Direction {
        static let output = 0
        static let input = 1
    }

    // VIRTIO_SND_PCM_FMT_S16, and the rates by their numbers (5.14.6.6.2).
    static let format: UInt8 = 5
    static let rates: [UInt8: Int] = [
        1: 8000, 2: 11025, 3: 16000, 4: 22050, 5: 32000, 6: 44100, 7: 48000,
    ]
    static let channels = 1...2
    private static let statusSize = 8
    private static let headerSize = 4
    // Far past every item of the specification.
    private static let largestItem: UInt32 = 256
    // VIRTIO_SND_R_PCM_SET_PARAMS, the longest request the device has.
    private static let longestRequest = 24

    struct Parameters: Codable, Equatable, Sendable {
        var bufferBytes: UInt32
        var periodBytes: UInt32
        var channels: UInt8
        var rate: UInt8

        var frameBytes: Int { Int(channels) * 2 }
        var framesPerSecond: Int { VirtioSound.rates[rate] ?? 48_000 }

        // What the driver may set (5.14.6.6.3.2).
        var refusal: Status? {
            guard VirtioSound.rates[rate] != nil, VirtioSound.channels.contains(Int(channels)) else {
                return .unsupported
            }
            guard periodBytes > 0, bufferBytes > 0, bufferBytes % periodBytes == 0 else { return .badMessage }
            return nil
        }
    }

    enum Life: String, Codable, Sendable {
        case idle, set, prepared, running, stopped

        // Whether the driver may give the stream buffers.
        var takesBuffers: Bool { self == .prepared || self == .running || self == .stopped }
    }

    private struct Transfer {
        var chain: Virtqueue.Chain
        // Bytes of frames the buffer holds or takes, and those that moved.
        var length: Int
        var moved = 0
        // When the last frame moved, for the one the device holds.
        var finished: Duration?
    }

    private struct Stream {
        var life = Life.idle
        var parameters: Parameters?
        var transfers: [Transfer] = []
        // The part of a frame the last packet left.
        var owed = 0.0
        var converter: SoundConverter?
        var recorded: [UInt8] = []
    }

    private let sound: MachineSound
    private let guestClock: @Sendable () -> Duration
    private var streams = [Stream(), Stream()]
    private var nextPacket: Duration?
    private var scheduler: IsochronousScheduler?

    init(
        memory: GuestMemory, sound: MachineSound, powerManaged: Bool = false,
        guestClock: @escaping @Sendable () -> Duration, schedules: Bool = true,
        interruptLine: @escaping @Sendable (Bool) -> Void, sendMessage: @escaping @Sendable (UInt64, UInt32) -> Void
    ) {
        self.sound = sound
        self.guestClock = guestClock
        // Multimedia, audio device.
        super.init(
            memory: memory, deviceType: 25, classCode: 0x04_0100, features: 0,
            queueSizes: [Self.controlSize, Self.controlSize, Self.transferSize, Self.transferSize],
            powerManaged: powerManaged, interruptLine: interruptLine, sendMessage: sendMessage)
        if schedules {
            scheduler = IsochronousScheduler(name: "virtio sound", guestClock: guestClock) { [weak self] in
                self?.service()
            }
        }
    }

    override func stop() {
        super.stop()
        scheduler?.stop()
    }

    // MARK: - Configuration (5.14.4)

    // No jacks, which Linux would report to Android as a headset, and no control elements.
    private static let jacks: [[UInt8]] = []

    private static let streamInfo: [[UInt8]] = [Direction.output, Direction.input].map { direction in
        AML.bytes(UInt32(0)) + AML.bytes(UInt32(0)) + AML.bytes(UInt64(1) << UInt64(format))
            + AML.bytes(rates.keys.reduce(UInt64(0)) { $0 | 1 << UInt64($1) })
            + [UInt8(direction), UInt8(channels.lowerBound), UInt8(channels.upperBound), 0, 0, 0, 0, 0]
    }

    // Mono, and front left and right, each way (5.14.6.9.1).
    private static let channelMaps: [[UInt8]] = [Direction.output, Direction.input].flatMap { direction in
        [[UInt8(2)], [UInt8(3), UInt8(4)]].map { positions in
            AML.bytes(UInt32(0)) + [UInt8(direction), UInt8(positions.count)] + positions
                + [UInt8](repeating: 0, count: 18 - positions.count)
        }
    }

    override func readDeviceSpecific(at offset: UInt64, width: Int) -> UInt64 {
        let counts = [Self.jacks.count, Self.streamInfo.count, Self.channelMaps.count, 0]
        return Self.read(counts.flatMap { AML.bytes(UInt32($0)) }, at: offset, width: width)
    }

    // MARK: - Queues

    override func process(queue index: Int) {
        switch index {
        case Queue.control: control()
        case Queue.transmit: takeTransfers(Direction.output)
        case Queue.receive: takeTransfers(Direction.input)
        default: break
        }
    }

    override func driverReady() {
        control()
        takeTransfers(Direction.output)
        takeTransfers(Direction.input)
    }

    override func resetDeviceSpecific() {
        if streams[Direction.input].life == .running { sound.microphoneStreamEnded() }
        streams = [Stream(), Stream()]
        nextPacket = nil
    }

    private static func queue(of direction: Int) -> Int {
        direction == Direction.output ? Queue.transmit : Queue.receive
    }

    private func take(from queue: Int) -> [Virtqueue.Chain] {
        guard isDriverReady, !isQuiesced else { return [] }
        do {
            return try queues[queue].takeAvailable(from: memory)
        } catch {
            needsReset()
            return []
        }
    }

    // MARK: - Control requests (5.14.6)

    private func control() {
        for chain in take(from: Queue.control) {
            let request = [UInt8](Virtqueue.read(chain, from: memory, limit: Self.longestRequest))
            let room = chain.writableLength
            guard room >= Self.headerSize else {
                complete(chain, written: 0, on: Queue.control)
                continue
            }
            let (status, items) = answer(request, room: room)
            let written = Virtqueue.write(Data(AML.bytes(status.rawValue) + items), into: chain, of: memory)
            complete(chain, written: written, on: Queue.control)
        }
    }

    private static func word(_ bytes: [UInt8], _ index: Int) -> UInt32? {
        let start = index * 4
        guard bytes.count >= start + 4 else { return nil }
        return (0..<4).reduce(0) { $0 | UInt32(bytes[start + $1]) << (8 * UInt32($1)) }
    }

    private func answer(_ request: [UInt8], room: Int) -> (Status, [UInt8]) {
        guard let code = Self.word(request, 0) else { return (.badMessage, []) }
        switch code {
        case Request.jackInfo: return Self.information(Self.jacks, for: request, room: room)
        case Request.streamInfo: return Self.information(Self.streamInfo, for: request, room: room)
        case Request.channelMapInfo: return Self.information(Self.channelMaps, for: request, room: room)
        case Request.setParameters: return (setParameters(request), [])
        case Request.prepare, Request.release, Request.start, Request.stop:
            guard let stream = Self.word(request, 1), stream < streams.count else { return (.badMessage, []) }
            return (change(Int(stream), code), [])
        default: return (.unsupported, [])
        }
    }

    // Each item in the size the driver has for it, cut or followed by zeros (5.14.6.1).
    private static func information(_ items: [[UInt8]], for request: [UInt8], room: Int) -> (Status, [UInt8]) {
        guard let start = word(request, 1), let count = word(request, 2), let size = word(request, 3),
            UInt64(start) + UInt64(count) <= UInt64(items.count),
            UInt64(count) * UInt64(size) <= UInt64(room - headerSize), size > 0 || count == 0
        else { return (.badMessage, []) }
        // The driver's size decides how much the answer takes.
        guard size <= largestItem else { return (.unsupported, []) }
        let asked = items[Int(start)..<Int(start) + Int(count)]
        return (
            .ok,
            asked.flatMap { item in
                item.prefix(Int(size)) + [UInt8](repeating: 0, count: max(0, Int(size) - item.count))
            }
        )
    }

    private func setParameters(_ request: [UInt8]) -> Status {
        guard request.count >= Self.longestRequest, let index = Self.word(request, 1), index < streams.count,
            let buffer = Self.word(request, 2), let period = Self.word(request, 3),
            let features = Self.word(request, 4), streams[Int(index)].life != .running
        else { return .badMessage }
        guard features == 0, request[21] == Self.format else { return .unsupported }
        let parameters = Parameters(
            bufferBytes: buffer, periodBytes: period, channels: request[20], rate: request[22])
        if let refusal = parameters.refusal { return refusal }
        giveBack(Int(index), .failed)
        streams[Int(index)] = Stream(life: .set, parameters: parameters)
        return .ok
    }

    // The stream's life (5.14.6.6.1). Linux prepares a stopped stream again without releasing it when it has none of
    // its buffers left.
    private func change(_ index: Int, _ code: UInt32) -> Status {
        let life = streams[index].life
        switch code {
        case Request.prepare where life != .idle && life != .running:
            guard makeConverter(index) else { return .failed }
            giveBack(index, .failed)
            streams[index].life = .prepared
            streams[index].owed = 0
            streams[index].recorded = []
        case Request.start where life == .prepared || life == .stopped:
            streams[index].life = .running
            if nextPacket == nil {
                nextPacket = guestClock() + Self.packet
            }
            scheduler?.wake()
        case Request.stop where life == .running:
            streams[index].life = .stopped
            if index == Direction.input { sound.microphoneStreamEnded() }
            if !streams.contains(where: { $0.life == .running }) { nextPacket = nil }
        case Request.release where life == .prepared || life == .stopped:
            // Also what the driver gave before the request and the device has yet to take (5.14.6.6.5.1).
            takeTransfers(index)
            giveBack(index, .ok)
            streams[index].life = .set
        default:
            return .badMessage
        }
        return .ok
    }

    private func makeConverter(_ index: Int) -> Bool {
        guard let parameters = streams[index].parameters else { return false }
        let guest = SoundConverter.Format(rate: parameters.framesPerSecond, channels: Int(parameters.channels))
        streams[index].converter =
            index == Direction.output
            ? SoundConverter(from: guest, to: SoundConverter.Format(rate: 48_000, channels: 2))
            : SoundConverter(from: SoundConverter.Format(rate: 48_000, channels: 1), to: guest)
        return streams[index].converter != nil
    }

    // MARK: - Buffers (5.14.6.8)

    private func takeTransfers(_ direction: Int) {
        let queue = Self.queue(of: direction)
        for chain in take(from: queue) {
            guard chain.writableLength >= Self.statusSize else {
                complete(chain, written: 0, on: queue)
                continue
            }
            let header = [UInt8](Virtqueue.read(chain, from: memory, limit: Self.headerSize))
            // A stream has its own queue, and an output's buffer is readable, an input's writable.
            let (frames, other) =
                direction == Direction.output
                ? (chain.readableLength - Self.headerSize, chain.writableLength - Self.statusSize)
                : (chain.writableLength - Self.statusSize, chain.readableLength - Self.headerSize)
            guard Self.word(header, 0) == UInt32(direction), frames > 0, other == 0,
                let parameters = streams[direction].parameters, frames % parameters.frameBytes == 0,
                streams[direction].life.takesBuffers
            else {
                complete(chain, written: finish(chain, .failed, recorded: 0), on: queue)
                continue
            }
            streams[direction].transfers.append(Transfer(chain: chain, length: frames))
        }
    }

    // Writes the status after the buffer; returns the bytes the device wrote (5.14.6.8.2).
    private func finish(_ chain: Virtqueue.Chain, _ status: Status, recorded: Int) -> Int {
        let bytes = AML.bytes(status.rawValue) + AML.bytes(UInt32(0))
        return recorded
            + bytes.withUnsafeBytes {
                Virtqueue.write($0, into: chain, at: chain.writableLength - Self.statusSize, of: memory)
            }
    }

    // Every buffer of the stream, as far as it got.
    private func giveBack(_ index: Int, _ status: Status) {
        let isInput = index == Direction.input
        let returned = streams[index].transfers.map { transfer in
            (
                chain: transfer.chain,
                written: finish(transfer.chain, status, recorded: isInput ? transfer.moved : 0)
            )
        }
        streams[index].transfers = []
        complete(returned, on: Self.queue(of: index))
    }

    // Buffers that moved whole, in order. The last one of a ring waits for the next, or for `holdLimit`.
    private func giveBackFinished(_ index: Int, at time: Duration) {
        guard let parameters = streams[index].parameters else { return }
        let holds = parameters.bufferBytes > parameters.periodBytes
        var returned: [(chain: Virtqueue.Chain, written: Int)] = []
        while let first = streams[index].transfers.first, first.moved == first.length {
            let finished = first.finished ?? time
            guard !holds || streams[index].transfers.count > 1 || time - finished >= Self.holdLimit else {
                streams[index].transfers[0].finished = finished
                break
            }
            streams[index].transfers.removeFirst()
            let recorded = index == Direction.input ? first.moved : 0
            returned.append((chain: first.chain, written: finish(first.chain, .ok, recorded: recorded)))
        }
        complete(returned, on: Self.queue(of: index))
    }

    // MARK: - Packets

    // On the scheduler's thread, or a test's: the packets due by the guest's clock, and when the next is.
    @discardableResult
    func service() -> Duration? {
        // The microphone's frames come without the device's lock, as for the USB device.
        if deviceLock.withLock({ isDriverReady && !isQuiesced && streams[Direction.input].life == .running }) {
            sound.prepare()
        }
        return deviceLock.withLock {
            guard isDriverReady, !isQuiesced, streams.contains(where: { $0.life == .running }) else {
                nextPacket = nil
                return nil
            }
            let now = guestClock()
            var next = nextPacket ?? now + Self.packet
            let late = Int((now - next) / Self.packet)
            if late > Self.mostLate {
                sound.missedService(count: late - Self.mostLate)
                next += Self.packet * (late - Self.mostLate)
            }
            while next <= now {
                if streams[Direction.output].life == .running { play(at: next) }
                if streams[Direction.input].life == .running { record(at: next) }
                next += Self.packet
            }
            nextPacket = next
            return next
        }
    }

    private func play(at time: Duration) {
        guard let parameters = streams[Direction.output].parameters else { return }
        let asked = Double(sound.feedbackValue()) / 65536
        streams[Direction.output].owed += asked * Double(parameters.framesPerSecond) / 48_000
        let frames = Int(streams[Direction.output].owed)
        streams[Direction.output].owed -= Double(frames)
        var left = frames * parameters.frameBytes
        var bytes: [UInt8] = []
        for position in streams[Direction.output].transfers.indices where left > 0 {
            let transfer = streams[Direction.output].transfers[position]
            let count = min(left, transfer.length - transfer.moved)
            guard count > 0 else { continue }
            bytes += Virtqueue.read(
                transfer.chain, from: memory, at: Self.headerSize + transfer.moved, count: count)
            streams[Direction.output].transfers[position].moved += count
            left -= count
        }
        if !bytes.isEmpty, let converter = streams[Direction.output].converter {
            let played = converter.convert(Self.samples(bytes))
            if !played.isEmpty { sound.play(Self.data(played)) }
        }
        giveBackFinished(Direction.output, at: time)
    }

    private func record(at time: Duration) {
        guard let converter = streams[Direction.input].converter else { return }
        let recorded = converter.convert(Self.samples([UInt8](sound.record(maximum: 98))))
        streams[Direction.input].recorded += Self.data(recorded)
        for position in streams[Direction.input].transfers.indices where !streams[Direction.input].recorded.isEmpty {
            let transfer = streams[Direction.input].transfers[position]
            let count = min(streams[Direction.input].recorded.count, transfer.length - transfer.moved)
            guard count > 0 else { continue }
            streams[Direction.input].recorded[..<count].withUnsafeBytes {
                _ = Virtqueue.write($0, into: transfer.chain, at: transfer.moved, of: memory)
            }
            streams[Direction.input].recorded.removeFirst(count)
            streams[Direction.input].transfers[position].moved += count
        }
        // The oldest frames go when the guest gives no buffer, whole ones, as `mostRecorded` is.
        let excess = streams[Direction.input].recorded.count - Self.mostRecorded
        if excess > 0 { streams[Direction.input].recorded.removeFirst(excess) }
        giveBackFinished(Direction.input, at: time)
    }

    private static func samples(_ bytes: [UInt8]) -> [Int16] {
        stride(from: 0, to: bytes.count - 1, by: 2).map {
            Int16(bitPattern: UInt16(bytes[$0]) | UInt16(bytes[$0 + 1]) << 8)
        }
    }

    private static func data(_ samples: [Int16]) -> Data {
        samples.map(\.littleEndian).withUnsafeBytes { Data($0) }
    }

    // MARK: - Saved state (ADR-0064)

    struct SavedTransfer: Codable, Equatable, Sendable {
        var head: UInt16
        var moved: Int
    }

    struct SavedStream: Codable, Equatable, Sendable {
        var life: Life
        var parameters: Parameters?
        var transfers: [SavedTransfer]
    }

    struct SavedState: Codable, Equatable, Sendable {
        var transport: TransportState
        var streams: [SavedStream]
    }

    func quiesce() {
        quiesceTransport()
    }

    func resume() {
        resumeTransport()
        let runs = deviceLock.withLock {
            driverReady()
            return streams.contains { $0.life == .running }
        }
        if runs { scheduler?.wake() }
    }

    func capture() -> DeviceState {
        deviceLock.withLock {
            .sound(
                SavedState(
                    transport: capturedTransport(),
                    streams: streams.map { stream in
                        SavedStream(
                            life: stream.life, parameters: stream.parameters,
                            transfers: stream.transfers.map { SavedTransfer(head: $0.chain.head, moved: $0.moved) })
                    }))
        }
    }

    func restore(_ saved: DeviceState) throws {
        let name = "the virtio sound device"
        guard case .sound(let saved) = saved else { throw DeviceState.mismatch(name, saved) }
        try deviceLock.withLock {
            try restoreTransport(saved.transport, device: name)
            guard saved.streams.count == streams.count else {
                throw DeviceState.invalid(name, "has streams this device does not have")
            }
            for (index, stream) in saved.streams.enumerated() {
                guard (stream.life == .idle) == (stream.parameters == nil), stream.parameters?.refusal == nil,
                    stream.life.takesBuffers || stream.transfers.isEmpty,
                    stream.transfers.count <= Int(queues[Self.queue(of: index)].size)
                else { throw DeviceState.invalid(name, "has a stream no driver could have set") }
                streams[index] = Stream(life: stream.life, parameters: stream.parameters)
                streams[index].transfers = try stream.transfers.map { try restored($0, of: index, name) }
                guard !stream.life.takesBuffers || makeConverter(index) else {
                    throw DeviceState.invalid(name, "has a stream this Mac cannot convert")
                }
            }
        }
    }

    private func restored(_ saved: SavedTransfer, of index: Int, _ name: String) throws -> Transfer {
        guard let chain = try? queues[Self.queue(of: index)].heldChain(from: saved.head, in: memory) else {
            throw DeviceState.invalid(name, "holds a buffer its ring does not describe")
        }
        let length =
            index == Direction.output
            ? chain.readableLength - Self.headerSize : chain.writableLength - Self.statusSize
        guard length > 0, chain.writableLength >= Self.statusSize, (0...length).contains(saved.moved),
            let frame = streams[index].parameters?.frameBytes, length % frame == 0, saved.moved % frame == 0
        else { throw DeviceState.invalid(name, "holds a buffer of another shape") }
        return Transfer(chain: chain, length: length, moved: saved.moved)
    }
}
