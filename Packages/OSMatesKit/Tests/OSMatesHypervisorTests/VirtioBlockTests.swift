import Foundation
import OSMatesTesting
import Synchronization
import Testing

@testable import OSMatesHypervisor

// The test plays Linux's virtio_blk and a bootloader's driver without VIRTIO_BLK_F_FLUSH (VIRTIO 1.3, 5.2).
@Suite(.timeLimit(.minutes(1))) final class VirtioBlockTests {
    typealias Feature = VirtioBlock.Feature
    typealias RequestType = VirtioBlock.RequestType
    typealias Status = VirtioBlock.Status

    static let all =
        VirtioPCIFunction.version1 | VirtioPCIFunction.indirectDescriptors | Feature.flush | Feature.discard
        | Feature.writeZeroes | Feature.multiqueue

    let driver = VirtioDriver()
    let events = Locked<[String]>([])
    var storage = ScriptedBlockStorage()
    var device: VirtioBlock!
    // The status byte of each request, by its chain's head.
    var statuses: [UInt16: VirtioDriver.Buffer] = [:]

    init() {
        use(storage)
    }

    deinit {
        storage.openEverything()
        device.close()
    }

    func makeDevice(_ storage: ScriptedBlockStorage) -> VirtioBlock {
        let sender = driver.interruptSender
        return VirtioBlock(
            memory: driver.memory, storage: storage, serial: "TEST", queueCount: 2, interruptLine: sender.line,
            sendMessage: sender.message, retryInterval: .milliseconds(20),
            stalled: { [events] path in events.withLock { $0.append("stalled \(path)") } },
            recovered: { [events] in events.withLock { $0.append("recovered") } })
    }

    func use(_ storage: ScriptedBlockStorage) {
        device?.close()
        self.storage = storage
        device = makeDevice(storage)
        driver.attach(device)
    }

    func start(features: UInt64 = VirtioBlockTests.all) {
        driver.start(features: features, queueSizes: [64, 64])
    }

    func header(_ type: UInt32, sector: UInt64 = 0) -> [UInt8] {
        AML.bytes(type) + AML.bytes(UInt32(0)) + AML.bytes(sector)
    }

    @discardableResult
    func send(
        _ type: UInt32, sector: UInt64 = 0, data: [UInt8] = [], room: VirtioDriver.Buffer? = nil, queue: Int = 0,
        indirect: Bool = false
    ) -> UInt16 {
        let status = driver.buffer([0xEE])
        let head = driver.post(
            on: queue,
            readable: [driver.buffer(header(type, sector: sector))] + (data.isEmpty ? [] : [driver.buffer(data)]),
            writable: (room.map { [$0] } ?? []) + [status], indirect: indirect)
        statuses[head] = status
        driver.notify(queue)
        return head
    }

    // The next request back on `queue`, or nil after a few seconds.
    func finished(on queue: Int = 0) throws -> (status: UInt8, written: Int) {
        let deadline = Date.now.addingTimeInterval(5)
        while Date.now < deadline {
            let used = device.deviceLock.withLock { driver.used(on: queue) }
            if let (head, written) = used.first, let status = statuses[head] {
                #expect(used.count == 1)
                return (driver.read(status)[0], written)
            }
            Thread.sleep(forTimeInterval: 0.001)
        }
        throw HypervisorError.unsupported("a request that never came back")
    }

    func status() throws -> UInt8 { try finished().status }

    static func segment(_ sector: UInt64, _ count: UInt32, flags: UInt32 = 0) -> [UInt8] {
        AML.bytes(sector) + AML.bytes(count) + AML.bytes(flags)
    }

    var needsReset: Bool { driver.common(0x14, width: 1) & 0x40 != 0 }

    // MARK: - Description

    @Test func describesItself() {
        #expect(device.readConfiguration(at: 0, width: 4) == 0x1042_1AF4)
        #expect(device.readConfiguration(at: 0x08, width: 4) >> 8 == 0x01_0000)
        #expect(driver.offeredFeatures & Self.all == Self.all)
        #expect(driver.offeredFeatures & Feature.readOnly == 0)
        #expect(driver.configuration(0, width: 8) == 2048, "sectors")
        #expect(driver.configuration(12, width: 4) == 254 && driver.configuration(20, width: 4) == 512)
        #expect(driver.configuration(34, width: 2) == 2, "queues")
        #expect(driver.configuration(44, width: 4) == 8, "sectors of a block the volume gives back")
        #expect(driver.configuration(56, width: 1) == 1)
    }

    @Test func aReadOnlyDiskOffersNoWrites() throws {
        use(ScriptedBlockStorage(readOnly: true))
        let writes = Feature.flush | Feature.discard | Feature.writeZeroes
        #expect(driver.offeredFeatures & (writes | Feature.readOnly) == Feature.readOnly)
        start(features: VirtioPCIFunction.version1)
        send(RequestType.write, data: [UInt8](repeating: 1, count: 512))
        #expect(try status() == Status.failed)
        #expect(storage.operations.isEmpty)
    }

    // MARK: - Requests

    @Test(arguments: [false, true]) func readsAndWrites(indirect: Bool) throws {
        start()
        let bytes = (0..<4096).map { UInt8(truncatingIfNeeded: $0 / 7) }
        send(RequestType.write, sector: 8, data: bytes, indirect: indirect)
        #expect(try finished() == (Status.done, 1))
        #expect(storage.contents(at: 4096, count: 4096) == bytes)
        #expect(device.bytesWritten == 4096)
        let room = driver.room(4096)
        send(RequestType.read, sector: 8, room: room, queue: 1, indirect: indirect)
        #expect(try finished(on: 1) == (Status.done, 4097))
        #expect(driver.read(room) == bytes)
    }

    // A bootloader reads megabytes with one request.
    @Test func movesARequestLargerThanItsBuffer() throws {
        let size = 3 * VirtioBlock.bufferSize + 512
        use(ScriptedBlockStorage(size: 1 << 20))
        let bytes = (0..<size).map { UInt8(truncatingIfNeeded: $0 / 511) }
        storage.store(bytes, at: 512)
        start()
        let room = driver.room(size)
        send(RequestType.read, sector: 1, room: room)
        #expect(try finished() == (Status.done, size + 1))
        #expect(driver.read(room) == bytes)
        send(RequestType.write, sector: 1, data: bytes.reversed())
        #expect(try status() == Status.done)
        #expect(storage.contents(at: 512, count: size) == bytes.reversed())
    }

    // The header, the data and the status may be cut anywhere (2.7.4).
    @Test func takesAnyFraming() throws {
        start()
        let data = [UInt8](repeating: 7, count: 512)
        let whole = header(RequestType.write, sector: 3) + data
        let status = driver.buffer([0xEE])
        let head = driver.post(
            on: 0, readable: [driver.buffer(Array(whole[..<10])), driver.buffer(Array(whole[10...]))],
            writable: [status])
        statuses[head] = status
        driver.notify(0)
        #expect(try self.status() == Status.done)
        #expect(storage.contents(at: 1536, count: 512) == data)
        let room = driver.room(513)
        let read = driver.post(on: 0, readable: [driver.buffer(header(RequestType.read, sector: 3))], writable: [room])
        statuses[read] = VirtioDriver.Buffer(address: room.address + 512, length: 1)
        driver.notify(0)
        #expect(try finished() == (Status.done, 513))
        #expect(driver.read(room, count: 512) == data)
    }

    @Test func namesItself() throws {
        start()
        let room = driver.room(20)
        send(RequestType.identity, room: room)
        #expect(try finished() == (Status.done, 21))
        #expect(driver.read(room) == Array("TEST".utf8) + [UInt8](repeating: 0, count: 16))
    }

    @Test func aFlushSyncs() throws {
        start()
        send(RequestType.write, data: [UInt8](repeating: 1, count: 512))
        #expect(try status() == Status.done)
        #expect(storage.syncs == 0)
        send(RequestType.flush)
        #expect(try status() == Status.done)
        #expect(storage.syncs == 1)
    }

    // The group answers such a flush at once, with the device's lock held if the notification asked it.
    @Test func aFlushWithNothingNewEnds() throws {
        start()
        for _ in 0..<2 {
            send(RequestType.flush)
            #expect(try status() == Status.done)
        }
        #expect(storage.syncs <= 1)
    }

    // Without the feature the driver takes a finished write for a permanent one (5.2.6.2).
    @Test func writesThroughWithoutTheFlushFeature() throws {
        start(features: VirtioPCIFunction.version1)
        send(RequestType.write, data: [UInt8](repeating: 1, count: 512))
        #expect(try status() == Status.done)
        #expect(storage.syncs == 1)
    }

    @Test func discardsWholeBlocks() throws {
        start()
        storage.store([UInt8](repeating: 9, count: 16384), at: 0)
        send(RequestType.discard, data: Self.segment(4, 20) + Self.segment(0, 0))
        #expect(try status() == Status.done)
        #expect(storage.operations == [.deallocate(offset: 4096, count: 8192)])
    }

    @Test func writesZeroes() throws {
        start()
        storage.store([UInt8](repeating: 9, count: 16384), at: 0)
        send(RequestType.writeZeroes, data: Self.segment(4, 20, flags: 1))
        #expect(try status() == Status.done)
        #expect(storage.contents(at: 2048, count: 10240).allSatisfy { $0 == 0 })
        #expect(storage.contents(at: 0, count: 2048).allSatisfy { $0 == 9 })
        #expect(storage.contents(at: 12288, count: 4096).allSatisfy { $0 == 9 })
        #expect(storage.operations.contains(.deallocate(offset: 4096, count: 8192)))
        send(RequestType.writeZeroes, data: Self.segment(24, 8))
        #expect(try status() == Status.done)
        #expect(storage.operations.last == .write(offset: 12288, count: 4096), "without unmap the blocks stay")
    }

    @Test func refusesWhatItCannotDo() throws {
        start()
        let sector = [UInt8](repeating: 1, count: 512)
        send(99)
        #expect(try finished() == (Status.unsupported, 1))
        send(RequestType.write, sector: 2048, data: sector)
        #expect(try status() == Status.failed, "past the end")
        send(RequestType.write, sector: .max, data: sector)
        #expect(try status() == Status.failed)
        send(RequestType.write, data: Array(sector.dropLast()))
        #expect(try status() == Status.failed, "part of a sector")
        send(RequestType.read, sector: 2047, room: driver.room(1024))
        #expect(try finished() == (Status.failed, 0))
        send(RequestType.identity, room: driver.room(4))
        #expect(try status() == Status.failed)
        send(RequestType.discard, data: Self.segment(0, 8, flags: 1))
        #expect(try status() == Status.unsupported)
        send(RequestType.discard, data: Self.segment(2047, 8))
        #expect(try status() == Status.failed)
        send(RequestType.discard, data: [1, 2, 3])
        #expect(try status() == Status.failed)
        send(RequestType.writeZeroes, data: Self.segment(0, VirtioBlock.zeroSectors + 1))
        #expect(try status() == Status.failed)
        #expect(storage.operations.isEmpty && !needsReset)
    }

    @Test func aDriverWithoutAFeatureCannotUseIt() throws {
        start(features: VirtioPCIFunction.version1)
        send(RequestType.discard, data: Self.segment(0, 8))
        #expect(try status() == Status.unsupported)
        send(RequestType.writeZeroes, data: Self.segment(0, 8))
        #expect(try status() == Status.unsupported)
    }

    @Test func aHostErrorFailsTheRequest() throws {
        start()
        storage.failNext("read", with: EIO)
        send(RequestType.read, room: driver.room(512))
        #expect(try finished() == (Status.failed, 0))
        storage.failNext("sync", with: EIO)
        send(RequestType.write, data: [UInt8](repeating: 1, count: 512))
        #expect(try status() == Status.done)
        send(RequestType.flush)
        #expect(try status() == Status.failed)
    }

    // MARK: - Malformed queues

    @Test func aRequestWithoutAHeaderOrAStatusNeedsAReset() {
        start()
        driver.post(on: 0, readable: [driver.buffer(header(RequestType.flush))])
        driver.notify(0)
        #expect(needsReset)
        start()
        driver.post(on: 0, readable: [driver.buffer([0, 0, 0])], writable: [driver.room(1)])
        driver.notify(0)
        #expect(needsReset)
    }

    @Test func aBufferOutsideMemoryNeedsAReset() {
        start()
        driver.post(
            on: 0, readable: [driver.buffer(header(RequestType.read))],
            writable: [VirtioDriver.Buffer(address: 0x10, length: 512), driver.room(1)])
        driver.notify(0)
        #expect(needsReset)
        #expect(storage.operations.isEmpty)
    }

    // MARK: - Resets

    // What a reset left running writes nothing into memory the driver took back (ADR-0052).
    @Test func aResetDropsWhatRuns() throws {
        start()
        storage.store([UInt8](repeating: 5, count: 512), at: 0)
        storage.hold(offset: 0)
        let room = driver.room(512)
        send(RequestType.read, room: room)
        #expect(storage.waitForGate { $0 == .read(offset: 0, count: 512) })
        driver.setCommon(0x14, 0, width: 1)
        storage.open(offset: 0)
        #expect(storage.waitUntilNothingWaits())
        #expect(device.quiesce() == .done)
        #expect(driver.read(room).allSatisfy { $0 == 0 })
        device.resume()
        start()
        send(RequestType.read, room: room)
        #expect(try finished() == (Status.done, 513))
    }

    // A write of the new driver's goes after an older one to the same place.
    @Test func aWriteWaitsForOneAResetLeft() throws {
        start()
        storage.hold(offset: 0)
        send(RequestType.write, data: [UInt8](repeating: 1, count: 512))
        #expect(storage.waitForGate { $0 == .write(offset: 0, count: 512) })
        start()
        send(RequestType.write, data: [UInt8](repeating: 2, count: 512))
        send(RequestType.write, sector: 1, data: [UInt8](repeating: 3, count: 512))
        #expect(try status() == Status.done, "one elsewhere does not wait")
        storage.open(offset: 0)
        #expect(try status() == Status.done)
        #expect(storage.contents(at: 0, count: 512) == [UInt8](repeating: 2, count: 512))
    }

    // MARK: - A full volume (ADR-0046)

    @Test func aFullVolumeHoldsTheWriteUntilThereIsRoom() async throws {
        start()
        storage.stopNextWrite(after: 512)
        storage.fill(writes: true, syncs: false)
        let bytes = [UInt8](repeating: 4, count: 1024)
        send(RequestType.write, data: bytes)
        try await eventuallyEvents(["stalled /Volumes/Scripted/disk.img"])
        #expect(device.quiesce() == .full)
        device.resume()
        #expect(driver.used(on: 0).isEmpty)
        storage.fill(writes: false, syncs: false)
        #expect(try status() == Status.done)
        #expect(storage.contents(at: 0, count: 1024) == bytes)
        try await eventuallyEvents(["stalled /Volumes/Scripted/disk.img", "recovered"])
    }

    @Test func aFullSyncHoldsTheFlush() async throws {
        start()
        storage.fill(writes: false, syncs: true)
        send(RequestType.write, data: [UInt8](repeating: 4, count: 512))
        #expect(try status() == Status.done)
        send(RequestType.flush)
        try await eventuallyEvents(["stalled /Volumes/Scripted/disk.img"])
        storage.fill(writes: false, syncs: false)
        #expect(try status() == Status.done)
    }

    @Test func aResetDropsWhatWaitsForRoom() async throws {
        start()
        storage.fill(writes: true, syncs: false)
        send(RequestType.write, data: [UInt8](repeating: 4, count: 512))
        try await eventuallyEvents(["stalled /Volumes/Scripted/disk.img"])
        start()
        try await eventuallyEvents(["stalled /Volumes/Scripted/disk.img", "recovered"])
        #expect(device.quiesce() == .done)
        device.resume()
    }

    func eventuallyEvents(_ expected: [String]) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while events.value != expected, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(events.value == expected)
    }

    // MARK: - Saved state (ADR-0064)

    @Test func aRestoreTakesTheRequestsRungMeanwhile() throws {
        start()
        send(RequestType.write, data: [UInt8](repeating: 6, count: 512))
        #expect(try status() == Status.done)
        #expect(device.quiesce() == .done)
        #expect(storage.syncs == 1)
        let room = driver.room(512)
        send(RequestType.read, room: room, queue: 1)
        let saved = device.capture()
        let restored = makeDevice(storage)
        try restored.restore(saved)
        #expect(restored.capture() == saved)
        driver.takeUp(restored)
        device = restored
        restored.resume()
        #expect(try finished(on: 1) == (Status.done, 513))
        #expect(driver.read(room) == [UInt8](repeating: 6, count: 512))
    }

    @Test func refusesAStateItCannotHave() throws {
        start()
        _ = device.quiesce()
        guard case .block(var saved) = device.capture() else {
            Issue.record("another device's state")
            return
        }
        let other = makeDevice(ScriptedBlockStorage(size: 1 << 19))
        defer { other.close() }
        #expect(throws: HypervisorError.self) { try other.restore(.block(saved)) }
        #expect(throws: HypervisorError.self) { try other.restore(.stateless) }
        let same = makeDevice(ScriptedBlockStorage())
        defer { same.close() }
        saved.deallocationBlock = 100
        #expect(throws: HypervisorError.self) { try same.restore(.block(saved)) }
        saved.deallocationBlock = 4096
        saved.transport.queues[0].descriptors = .max - 15
        #expect(throws: HypervisorError.self) { try same.restore(.block(saved)) }
    }
}
