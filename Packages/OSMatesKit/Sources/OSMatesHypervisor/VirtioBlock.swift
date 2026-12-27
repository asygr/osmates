import Darwin
import Foundation
import Synchronization
import os

// VIRTIO 1.3, 5.2, whose section numbers these are, on a disk image: the disk of a guest whose firmware or kernel has no
// NVMe driver. As the NVMe controller's, transfers run off the vCPU threads through host buffers, a reset waits for none
// of them, and what a full volume refuses waits for room (ADR-0046, ADR-0052).
final class VirtioBlock: VirtioPCIFunction, MachineDisk, @unchecked Sendable {
    static let sectorSize = 512
    static let queueSize: UInt16 = 256
    static let queueLimit = 8
    // Two descriptors go to the header and the status.
    static let segmentLimit = UInt32(queueSize) - 2
    static let threads = 16
    // A longer request moves in pieces.
    static let bufferSize = 256 << 10
    static let discardSegments = 64
    static let discardSectors: UInt32 = 1 << 21
    static let zeroSectors: UInt32 = 1 << 15

    // 5.2.3.
    enum Feature {
        static let segmentMaximum: UInt64 = 1 << 2
        static let blockSize: UInt64 = 1 << 6
        static let readOnly: UInt64 = 1 << 5
        static let flush: UInt64 = 1 << 9
        static let multiqueue: UInt64 = 1 << 12
        static let discard: UInt64 = 1 << 13
        static let writeZeroes: UInt64 = 1 << 14
    }

    // 5.2.6.
    enum RequestType {
        static let read: UInt32 = 0
        static let write: UInt32 = 1
        static let flush: UInt32 = 4
        static let identity: UInt32 = 8
        static let discard: UInt32 = 11
        static let writeZeroes: UInt32 = 13
    }

    enum Status {
        static let done: UInt8 = 0
        static let failed: UInt8 = 1
        static let unsupported: UInt8 = 2
    }

    private static let headerSize = 16
    private static let segmentSize = 16
    private static let identitySize = 20
    private static let slowHostCall = Duration.seconds(5)
    private static let logger = Logger(subsystem: "com.osmates.OSMates", category: "hypervisor")

    private struct Request: Sendable {
        var queue: Int
        var chain: Virtqueue.Chain
        var generation: Int
        // Without VIRTIO_BLK_F_FLUSH a write is done once it is on permanent storage (5.2.6.2).
        var writesThrough: Bool
    }

    // What is left to do for a request.
    private enum Work: Sendable {
        case read(offset: UInt64, count: Int)
        // `done` bytes of the `count` went through.
        case write(offset: UInt64, count: Int, done: Int)
        case deallocate([Range<UInt64>])
        case zero(ZeroRun)
        case synchronize
    }

    // The volume's blocks in `hole` are punched first, then `ranges` written with zeros.
    private struct ZeroRun: Sendable {
        var range: Range<UInt64>
        var hole: Range<UInt64>?
        var ranges: [Range<UInt64>]
    }

    private enum Parsed {
        case work(Work)
        case answer(UInt8, fills: Bool = false)
    }

    private struct Held: Sendable {
        var request: Request
        var work: Work
    }

    private let storage: any BlockStorage
    private let sectors: UInt64
    private let serial: String
    // What the guest was told of the image, which a restored disk keeps on any volume.
    private var deallocationBlock: UInt64
    private let pool: BlockIOThreads
    private let writes = RunningWrites(share: threads / 2)
    private let group: SynchronizationGroup
    private let notices: DispatchQueue
    private let retryInterval: DispatchTimeInterval
    private let stalled: @Sendable (String) -> Void
    private let recovered: @Sendable () -> Void
    // Moves on with `deviceLock` and `progress` held.
    private let generation = Atomic(0)
    private let written = Atomic<UInt64>(0)
    private let reportedLeftRanges = Atomic(false)

    // Guards what follows.
    private let progress = NSCondition()
    // Requests taken and not returned, held ones too.
    private var active = 0
    private var held: [Held] = []
    private var isStalled = false
    private var isRetryScheduled = false
    private var isClosed = false

    init(
        memory: GuestMemory, storage: any BlockStorage, serial: String, queueCount: Int = 1, powerManaged: Bool = false,
        interruptLine: @escaping @Sendable (Bool) -> Void, sendMessage: @escaping @Sendable (UInt64, UInt32) -> Void,
        retryInterval: DispatchTimeInterval = .seconds(2),
        stalled: @escaping @Sendable (String) -> Void = { _ in }, recovered: @escaping @Sendable () -> Void = {}
    ) {
        self.storage = storage
        sectors = storage.size / UInt64(Self.sectorSize)
        self.serial = serial
        deallocationBlock = storage.deallocationBlock ?? 0
        pool = BlockIOThreads(name: "virtio-blk \(serial)", count: Self.threads, bufferSize: Self.bufferSize)
        group = SynchronizationGroup(
            storage: storage, label: "com.osmates.hypervisor.virtio-blk.\(serial).sync", name: "virtio-blk \(serial)")
        notices = DispatchQueue(label: "com.osmates.hypervisor.virtio-blk.\(serial).notices")
        self.retryInterval = retryInterval
        self.stalled = stalled
        self.recovered = recovered
        var features = Feature.segmentMaximum | Feature.blockSize | Feature.multiqueue
        features |= storage.isReadOnly ? Feature.readOnly : Feature.flush | Feature.discard | Feature.writeZeroes
        super.init(
            memory: memory, deviceType: 2, classCode: 0x01_0000, features: features,
            queueSizes: [UInt16](repeating: Self.queueSize, count: min(max(queueCount, 1), Self.queueLimit)),
            powerManaged: powerManaged, interruptLine: interruptLine, sendMessage: sendMessage)
    }

    var path: String { storage.path }
    var isReadOnly: Bool { storage.isReadOnly }
    var bytesWritten: UInt64 { written.load(ordering: .relaxed) }

    // MARK: - Configuration (5.2.4)

    override func readDeviceSpecific(at offset: UInt64, width: Int) -> UInt64 {
        let alignment = UInt32(max(deallocationBlock, UInt64(Self.sectorSize)) / UInt64(Self.sectorSize))
        let geometry = [UInt8](repeating: 0, count: 4)
        let topology = [UInt8](repeating: 0, count: 8)
        var bytes = AML.bytes(sectors) + AML.bytes(UInt32(0)) + AML.bytes(Self.segmentLimit) + geometry
        bytes += AML.bytes(UInt32(Self.sectorSize)) + topology + [0, 0] + AML.bytes(UInt16(queues.count))
        bytes += AML.bytes(Self.discardSectors) + AML.bytes(UInt32(Self.discardSegments)) + AML.bytes(alignment)
        bytes += AML.bytes(Self.zeroSectors) + AML.bytes(UInt32(1)) + [deallocationBlock == 0 ? 0 : 1, 0, 0, 0]
        return Self.read(bytes, at: offset, width: width)
    }

    // MARK: - Queues

    override func process(queue index: Int) {
        take(from: index)
    }

    override func driverReady() {
        for index in queues.indices {
            take(from: index)
        }
    }

    // With `deviceLock` held. What still runs is of an earlier generation, and dropped when it returns.
    override func resetDeviceSpecific() {
        dropRequests(notifying: true)
    }

    private func dropRequests(notifying: Bool) {
        let next = progress.withLock { () -> Int in
            active -= held.count
            held = []
            if notifying {
                markStalled(false)
            } else {
                isStalled = false
                isClosed = true
            }
            progress.broadcast()
            return generation.wrappingAdd(1, ordering: .sequentiallyConsistent).newValue
        }
        for job in writes.reset(to: next) {
            job()
        }
    }

    // Once this returns no host call runs, no guest memory is touched and the image is closed.
    func close() {
        super.stop()
        deviceLock.withLock { dropRequests(notifying: false) }
        pool.stop()
        group.close()
        storage.close()
    }

    // With `deviceLock` held.
    private func take(from index: Int) {
        guard isDriverReady, !isQuiesced else { return }
        let chains: [Virtqueue.Chain]
        do {
            chains = try queues[index].takeAvailable(from: memory)
        } catch {
            needsReset()
            return
        }
        for chain in chains {
            // Without room for a status there is nothing to answer into.
            guard chain.writableLength > 0, let header = header(of: chain) else {
                needsReset()
                return
            }
            let request = Request(
                queue: index, chain: chain, generation: generation.load(ordering: .relaxed),
                writesThrough: negotiatedFeatures & Feature.flush == 0)
            switch parse(header, request) {
            case .answer(let status, let fills):
                answer(request, status, fills: fills)
            case .work(let work):
                progress.withLock { active += 1 }
                submit(work, request)
            }
        }
    }

    // MARK: - Requests (5.2.6)

    private func header(of chain: Virtqueue.Chain) -> (type: UInt32, sector: UInt64)? {
        guard let bytes = bytes(of: chain, count: Self.headerSize) else { return nil }
        return bytes.withUnsafeBytes {
            (
                UInt32(littleEndian: $0.loadUnaligned(as: UInt32.self)),
                UInt64(littleEndian: $0.loadUnaligned(fromByteOffset: 8, as: UInt64.self))
            )
        }
    }

    private func bytes(of chain: Virtqueue.Chain, from offset: Int = 0, count: Int) -> [UInt8]? {
        guard chain.readableLength >= offset + count else { return nil }
        var bytes = [UInt8](repeating: 0, count: count)
        let copied = bytes.withUnsafeMutableBytes { Virtqueue.copy(chain, from: memory, at: offset, into: $0) }
        return copied == count ? bytes : nil
    }

    // The driver's features decide what a request may ask; the layout of its buffers says nothing (2.7.4).
    private func parse(_ header: (type: UInt32, sector: UInt64), _ request: Request) -> Parsed {
        let chain = request.chain
        let failed = Parsed.answer(Status.failed)
        let unsupported = Parsed.answer(Status.unsupported)
        switch header.type {
        case RequestType.read:
            let count = chain.writableLength - 1
            guard let offset = place(header.sector, count: count) else { return failed }
            return count == 0 ? .answer(Status.done) : .work(.read(offset: offset, count: count))
        case RequestType.write:
            let count = chain.readableLength - Self.headerSize
            guard !storage.isReadOnly, let offset = place(header.sector, count: count) else { return failed }
            return count == 0 ? .answer(Status.done) : .work(.write(offset: offset, count: count, done: 0))
        case RequestType.flush:
            return .work(.synchronize)
        case RequestType.identity:
            guard chain.writableLength == Self.identitySize + 1 else { return failed }
            let name = Array(serial.utf8.prefix(Self.identitySize))
            let padding = [UInt8](repeating: 0, count: Self.identitySize - name.count)
            Virtqueue.write(Data(name + padding), into: chain, of: memory)
            return .answer(Status.done, fills: true)
        case RequestType.discard where negotiatedFeatures & Feature.discard != 0:
            return parseDiscard(chain) ?? failed
        case RequestType.writeZeroes where negotiatedFeatures & Feature.writeZeroes != 0:
            return parseZeroes(chain) ?? failed
        default:
            return unsupported
        }
    }

    // The byte a transfer of `count` starts at, for whole sectors of the disk.
    private func place(_ sector: UInt64, count: Int) -> UInt64? {
        guard count % Self.sectorSize == 0, sector <= sectors, UInt64(count / Self.sectorSize) <= sectors - sector
        else {
            return nil
        }
        return sector * UInt64(Self.sectorSize)
    }

    private struct Segment {
        var range: Range<UInt64>
        var flags: UInt32
    }

    // Nil for a list that is not whole segments, too long or outside the disk.
    private func segments(of chain: Virtqueue.Chain, limit: Int, sectorLimit: UInt32) -> [Segment]? {
        let count = chain.readableLength - Self.headerSize
        guard count > 0, count % Self.segmentSize == 0, count / Self.segmentSize <= limit,
            let bytes = bytes(of: chain, from: Self.headerSize, count: count)
        else { return nil }
        var segments: [Segment] = []
        for start in stride(from: 0, to: count, by: Self.segmentSize) {
            let (sector, length, flags) = bytes.withUnsafeBytes {
                (
                    UInt64(littleEndian: $0.loadUnaligned(fromByteOffset: start, as: UInt64.self)),
                    UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: start + 8, as: UInt32.self)),
                    UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: start + 12, as: UInt32.self))
                )
            }
            guard length <= sectorLimit, sector <= sectors, UInt64(length) <= sectors - sector else { return nil }
            let size = UInt64(Self.sectorSize)
            segments.append(Segment(range: sector * size..<(sector + UInt64(length)) * size, flags: flags))
        }
        return segments
    }

    // A discard is a hint: what the volume cannot give back stays (5.2.6.2).
    private func parseDiscard(_ chain: Virtqueue.Chain) -> Parsed? {
        guard
            let segments = segments(
                of: chain, limit: Self.discardSegments, sectorLimit: Self.discardSectors)
        else { return nil }
        guard segments.allSatisfy({ $0.flags == 0 }) else {
            return .answer(Status.unsupported)
        }
        let holes = segments.compactMap { hole(in: $0.range) }
        return holes.isEmpty ? .answer(Status.done) : .work(.deallocate(holes))
    }

    private func parseZeroes(_ chain: Virtqueue.Chain) -> Parsed? {
        guard let segment = segments(of: chain, limit: 1, sectorLimit: Self.zeroSectors)?.first else { return nil }
        guard segment.flags & ~1 == 0 else { return .answer(Status.unsupported) }
        guard !segment.range.isEmpty else { return .answer(Status.done) }
        let hole = segment.flags & 1 != 0 ? hole(in: segment.range) : nil
        return .work(.zero(ZeroRun(range: segment.range, hole: hole, ranges: [segment.range])))
    }

    private func hole(in range: Range<UInt64>) -> Range<UInt64>? {
        guard let block = storage.deallocationBlock else { return nil }
        return range.wholeBlocks(of: block, end: sectors * UInt64(Self.sectorSize))
    }

    // With `deviceLock` held: the status is the last writable byte. The used length counts what is written from the first
    // on, so all of them or none (2.7.8.2).
    private func answer(_ request: Request, _ status: UInt8, fills: Bool = false) {
        let room = request.chain.writableLength
        withUnsafeBytes(of: status) {
            _ = Virtqueue.write($0, into: request.chain, at: room - 1, of: memory)
        }
        complete(request.chain, written: fills || room == 1 ? room : 0, on: request.queue)
    }

    // MARK: - Work, on the I/O threads

    private func isCurrent(_ request: Request) -> Bool {
        generation.load(ordering: .sequentiallyConsistent) == request.generation
    }

    // Guest memory is touched only with `deviceLock` held, in the request's generation (ADR-0052).
    private func whileCurrent(_ request: Request, _ body: () -> Void) -> Bool {
        deviceLock.withLock {
            guard isCurrent(request), isDriverReady else { return false }
            body()
            return true
        }
    }

    private func complete(_ request: Request, _ status: UInt8, fills: Bool = false) {
        _ = whileCurrent(request) { answer(request, status, fills: fills) }
        finish()
    }

    private func finish() {
        progress.withLock {
            active -= 1
            progress.broadcast()
        }
    }

    private func submit(_ work: Work, _ request: Request) {
        let submitted = pool.submit { [self] buffer in
            // Not on the vCPU, which holds `deviceLock`: with nothing new to sync, the group answers at once.
            if case .synchronize = work { return synchronize(request) }
            start(work, request, buffer)
        }
        if !submitted { finish() }
    }

    // The part of the disk a request moves, for the writes a reset left running (ADR-0052).
    private static func extent(of work: Work) -> (range: Range<UInt64>, isWrite: Bool) {
        switch work {
        case .read(let offset, let count): (offset..<offset + UInt64(count), false)
        case .write(let offset, let count, let done): (offset + UInt64(done)..<offset + UInt64(count), true)
        case .deallocate(let ranges):
            ((ranges.map(\.lowerBound).min() ?? 0)..<(ranges.map(\.upperBound).max() ?? 0), true)
        case .zero(let run): (run.range, true)
        case .synchronize: (0..<0, false)
        }
    }

    private func start(_ work: Work, _ request: Request, _ buffer: UnsafeMutableRawBufferPointer) {
        guard isCurrent(request) else { return finish() }
        let (range, isWrite) = Self.extent(of: work)
        let resume: RunningWrites.Resume = { [self] admission in
            if case .stale = admission { return finish() }
            let submitted = pool.submit { [self] buffer in
                if let rest = carryOut(work, request, admission, buffer) { hold(rest, request) }
            }
            if !submitted {
                end(admission)
                finish()
            }
        }
        switch writes.admit(range, generation: request.generation, isWrite: isWrite, resume: resume) {
        case .parked: break
        case .stale: finish()
        case let admission:
            if let rest = carryOut(work, request, admission, buffer) { hold(rest, request) }
        }
    }

    private func end(_ admission: RunningWrites.Admission) {
        guard case .write(let token) = admission else { return }
        for job in writes.end(token) {
            job()
        }
    }

    // Returns what a full volume left; otherwise the request ended or went on to its sync.
    private func carryOut(
        _ work: Work, _ request: Request, _ admission: RunningWrites.Admission,
        _ buffer: UnsafeMutableRawBufferPointer
    ) -> Work? {
        let outcome: Outcome
        switch work {
        case .read(let offset, let count): outcome = read(count, at: offset, request, buffer)
        case .write(let offset, let count, let done): outcome = write(count, at: offset, from: done, request, buffer)
        case .deallocate(let ranges): outcome = deallocate(ranges, request)
        case .zero(let run): outcome = zero(run, request)
        case .synchronize: outcome = .written
        }
        if case .write = admission { group.changed() }
        end(admission)
        switch outcome {
        case .stale: finish()
        case .failed: complete(request, Status.failed)
        case .full(let rest): return rest
        case .read: complete(request, Status.done, fills: true)
        case .written where request.writesThrough: synchronize(request)
        case .written: complete(request, Status.done)
        }
        return nil
    }

    private enum Outcome {
        case read
        case written
        case full(Work)
        case failed
        case stale
    }

    private func read(
        _ count: Int, at offset: UInt64, _ request: Request, _ buffer: UnsafeMutableRawBufferPointer
    ) -> Outcome {
        var done = 0
        while done < count {
            let piece = UnsafeMutableRawBufferPointer(rebasing: buffer[..<min(count - done, buffer.count)])
            let start = offset + UInt64(done)
            guard hostCall("read", piece.count, at: start, { storage.read(into: piece, at: start) }) == .done else {
                return .failed
            }
            let isCopied = whileCurrent(request) {
                Virtqueue.write(UnsafeRawBufferPointer(piece), into: request.chain, at: done, of: memory)
            }
            guard isCopied else { return .stale }
            done += piece.count
        }
        return .read
    }

    private func write(
        _ count: Int, at offset: UInt64, from first: Int, _ request: Request, _ buffer: UnsafeMutableRawBufferPointer
    ) -> Outcome {
        var done = first
        while done < count {
            let piece = UnsafeMutableRawBufferPointer(rebasing: buffer[..<min(count - done, buffer.count)])
            let isCopied = whileCurrent(request) {
                _ = Virtqueue.copy(request.chain, from: memory, at: Self.headerSize + done, into: piece)
            }
            guard isCopied else { return .stale }
            let start = offset + UInt64(done)
            let result = hostCall("write", piece.count, at: start) {
                storage.write(from: UnsafeRawBufferPointer(piece), at: start)
            }
            switch result {
            case .done:
                done += piece.count
                written.add(UInt64(piece.count), ordering: .relaxed)
            case .full(let transferred):
                written.add(UInt64(transferred), ordering: .relaxed)
                return .full(.write(offset: offset, count: count, done: done + transferred))
            case .failed:
                return .failed
            }
        }
        return .written
    }

    private func deallocate(_ ranges: [Range<UInt64>], _ request: Request) -> Outcome {
        for range in ranges {
            guard isCurrent(request) else { return .stale }
            if case .failed = punch(range) { return .failed }
        }
        return .written
    }

    // The ends of the hole that are not whole blocks are written; without a hole, all of it is.
    private func zero(_ run: ZeroRun, _ request: Request) -> Outcome {
        var run = run
        if let hole = run.hole {
            guard isCurrent(request) else { return .stale }
            run.hole = nil
            if punch(hole) == .done {
                run.ranges = [
                    run.range.lowerBound..<hole.lowerBound,
                    min(hole.upperBound, run.range.upperBound)..<run.range.upperBound,
                ].filter { !$0.isEmpty }
            }
        }
        while let range = run.ranges.first {
            guard isCurrent(request) else { return .stale }
            let count = min(range.upperBound - range.lowerBound, UInt64(Self.zeros.count))
            let result = Self.zeros.withUnsafeBytes { zeros in
                hostCall("write", Int(count), at: range.lowerBound) {
                    storage.write(from: UnsafeRawBufferPointer(rebasing: zeros[..<Int(count)]), at: range.lowerBound)
                }
            }
            let moved: UInt64
            switch result {
            case .done: moved = count
            case .full(let transferred): moved = UInt64(transferred)
            case .failed: return .failed
            }
            written.add(moved, ordering: .relaxed)
            let rest = range.lowerBound + moved..<range.upperBound
            run.ranges[0] = rest
            if rest.isEmpty { run.ranges.removeFirst() }
            if case .full = result { return .full(.zero(run)) }
        }
        return .written
    }

    private static let zeros = [UInt8](repeating: 0, count: 1 << 20)

    private func punch(_ range: Range<UInt64>) -> DeallocationResult {
        let result = hostCall("deallocation", range.count, at: range.lowerBound) { storage.deallocate(range) }
        switch result {
        case .done:
            break
        case .left(let error), .failed(let error):
            guard !reportedLeftRanges.exchange(true, ordering: .relaxed) else { break }
            Self.logger.notice(
                "virtio-blk \(self.serial, privacy: .public) keeps blocks the guest freed: \(String(cString: strerror(error)), privacy: .public)"
            )
        }
        return result
    }

    private func hostCall<Result>(_ kind: StaticString, _ count: Int, at offset: UInt64, _ call: () -> Result) -> Result
    {
        let started = ContinuousClock.now
        let result = call()
        let took = ContinuousClock.now - started
        if took >= Self.slowHostCall {
            Self.logger.notice(
                "virtio-blk \(self.serial, privacy: .public): a \(kind, privacy: .public) of \(count) at \(offset) took \(took / .seconds(1), format: .fixed(precision: 1)) s on the host"
            )
        }
        return result
    }

    // MARK: - Syncs and a full volume

    private func synchronize(_ request: Request) {
        group.synchronize { [self] result in
            switch result {
            case .done: complete(request, Status.done)
            case .full: hold(.synchronize, request)
            case .failed: complete(request, Status.failed)
            }
        }
    }

    // After what waits already.
    private func hold(_ work: Work, _ request: Request) {
        let isHeld = progress.withLock { () -> Bool in
            guard isCurrent(request), !isClosed else { return false }
            held.append(Held(request: request, work: work))
            progress.broadcast()
            markStalled(true)
            scheduleRetry()
            return true
        }
        if !isHeld { finish() }
    }

    // With `progress` held. The machine hears of it in order, from one queue.
    private func markStalled(_ stalls: Bool) {
        guard stalls != isStalled else { return }
        isStalled = stalls
        let (stalled, recovered, path) = (self.stalled, self.recovered, storage.path)
        notices.async { stalls ? stalled(path) : recovered() }
    }

    // With `progress` held.
    private func scheduleRetry() {
        guard !isRetryScheduled else { return }
        isRetryScheduled = true
        notices.asyncAfter(deadline: .now() + retryInterval) { [weak self] in
            guard let self else { return }
            guard pool.submit({ [self] buffer in retry(buffer) }) else {
                return progress.withLock { isRetryScheduled = false }
            }
        }
    }

    // In order: the first that still finds no room waits for the next try.
    private func retry(_ buffer: UnsafeMutableRawBufferPointer) {
        while true {
            let next = progress.withLock { () -> Held? in
                guard !held.isEmpty else {
                    isRetryScheduled = false
                    markStalled(false)
                    return nil
                }
                return held.removeFirst()
            }
            guard let next else { return }
            guard let left = retry(next, buffer) else { continue }
            let isKept = progress.withLock { () -> Bool in
                isRetryScheduled = false
                let keeps = isCurrent(next.request) && !isClosed
                if keeps { held.insert(Held(request: next.request, work: left), at: 0) }
                progress.broadcast()
                if !held.isEmpty { scheduleRetry() }
                return keeps
            }
            if !isKept { finish() }
            return
        }
    }

    // What is left of a held request once tried again: all of it when it would wait for another write.
    private func retry(_ item: Held, _ buffer: UnsafeMutableRawBufferPointer) -> Work? {
        guard isCurrent(item.request) else {
            finish()
            return nil
        }
        if case .synchronize = item.work {
            switch storage.synchronize() {
            case .done: complete(item.request, Status.done)
            case .full: return item.work
            case .failed: complete(item.request, Status.failed)
            }
            return nil
        }
        let range = Self.extent(of: item.work).range
        switch writes.admit(range, generation: item.request.generation, isWrite: true, resume: nil) {
        case .parked:
            return item.work
        case .stale:
            finish()
            return nil
        case let admission:
            return carryOut(item.work, item.request, admission, buffer)
        }
    }

    // MARK: - Saved state (ADR-0064)

    // A quiesced disk has no request under way.
    struct SavedState: Codable, Equatable, Sendable {
        var transport: TransportState
        var sectors: UInt64
        var deallocationBlock: UInt64
    }

    // For a snapshot (ADR-0029): takes no requests, waits for those taken, and syncs the image.
    func quiesce() -> SyncResult {
        quiesceTransport()
        let isHeld = progress.withLock { () -> Bool in
            while active > held.count {
                progress.wait()
            }
            return !held.isEmpty
        }
        return isHeld ? .full : storage.synchronize()
    }

    func resume() {
        resumeTransport()
        deviceLock.withLock { driverReady() }
    }

    func capture() -> DeviceState {
        deviceLock.withLock {
            .block(
                SavedState(transport: capturedTransport(), sectors: sectors, deallocationBlock: deallocationBlock))
        }
    }

    func restore(_ saved: DeviceState) throws {
        let name = "virtio-blk \(serial)"
        guard case .block(let saved) = saved else { throw DeviceState.mismatch(name, saved) }
        guard saved.sectors == sectors else {
            throw DeviceState.invalid(name, "had a disk of \(saved.sectors) sectors and has one of \(sectors)")
        }
        guard saved.deallocationBlock % UInt64(Self.sectorSize) == 0, saved.deallocationBlock <= 1 << 30 else {
            throw DeviceState.invalid(name, "gives back blocks of a size it cannot have")
        }
        try deviceLock.withLock {
            try restoreTransport(saved.transport, device: name)
            deallocationBlock = saved.deallocationBlock
        }
    }
}
