import Foundation
import OSMatesTesting
import Synchronization
import Testing

@testable import OSMatesHypervisor

// The test plays Linux's virtio_balloon with free page reporting (VIRTIO 1.3, 5.5, ADR-0294).
@Suite(.timeLimit(.minutes(1))) final class VirtioBalloonTests {
    // The blocks the device gave back, and what each gives.
    final class Memory: Sendable {
        struct Lost: Error {}

        let blocks = Mutex<[UInt64]>([])
        let answer = Mutex<(@Sendable (UInt64) throws -> GuestRAM.GivenBack)>({ _ in .returned })
        let failures = Mutex<[String]>([])

        func giveBack(_ block: UInt64) throws -> GuestRAM.GivenBack {
            blocks.withLock { $0.append(block) }
            return try answer.withLock { $0 }(block)
        }
    }

    let driver = VirtioDriver()
    let memory = Memory()
    var device: VirtioBalloon!

    static let block = GuestRAM.block
    static let features = VirtioPCIFunction.version1 | VirtioBalloon.reporting

    init() {
        device = makeDevice()
        driver.attach(device)
    }

    deinit {
        device.stop()
    }

    func makeDevice() -> VirtioBalloon {
        let sender = driver.interruptSender
        return VirtioBalloon(
            memory: driver.memory, giveBack: { [memory] in try memory.giveBack($0) },
            failed: { [memory] reason in memory.failures.withLock { $0.append(reason) } },
            interruptLine: sender.line, sendMessage: sender.message)
    }

    func start(features: UInt64 = features, queues: Int = 5, vectors: Bool = false) {
        driver.start(features: features, queueSizes: [UInt16](repeating: 64, count: queues), vectors: vectors)
        // The pass for DRIVER_OK would take the first buffers of a test's report on its own.
        device.drain()
    }

    // Blocks from the 5th on, past the rings and the driver's heap.
    static func address(_ block: UInt64) -> UInt64 { VirtioDriver.base + (4 + block) * Self.block }

    static func blocks(_ first: UInt64, count: Int = 1) -> VirtioDriver.Buffer {
        VirtioDriver.Buffer(address: address(first), length: count * Int(block))
    }

    var givenBack: [UInt64] { memory.blocks.withLock { $0 } }

    @Test func describesItself() {
        #expect(device.readConfiguration(at: 0, width: 4) == 0x1045_1AF4, "virtio-balloon, non-transitional")
        #expect(driver.offeredFeatures & 0xFF_FFFF == VirtioBalloon.reporting, "free page reporting alone")
        #expect(driver.common(0x12, width: 2) == 5, "reporting_vq is queue 4")
        driver.setCommon(0x16, 2, width: 2)
        #expect(driver.common(0x18, width: 2) >= 32, "Linux refuses a shorter queue")
        for offset in stride(from: 0, to: 16, by: 4) as StrideTo<UInt64> {
            #expect(driver.configuration(offset, width: 4) == 0, "num_pages asks for nothing")
        }
    }

    // Linux posts each block as a chain of one buffer, and waits for all of them.
    @Test(arguments: [VirtioBalloon.Queue.linuxReporting, VirtioBalloon.Queue.reporting])
    func givesBackAReport(_ queue: Int) {
        start(queues: queue + 1, vectors: true)
        let heads = (0..<4).map { driver.post(on: queue, writable: [Self.blocks($0 * 2, count: 2)]) }
        driver.notify(queue)
        device.drain()
        #expect(givenBack == (0..<8).map(Self.address))
        let used = driver.used(on: queue)
        #expect(used.map(\.head) == heads && used.allSatisfy { $0.written == 0 })
        #expect(driver.messages == [UInt32(101 + queue)], "one interrupt for the report")
    }

    @Test func leavesAPieceOfABlock() {
        start()
        let half = Int(Self.block) / 2
        for buffer in [
            VirtioDriver.Buffer(address: Self.address(0), length: half),
            VirtioDriver.Buffer(address: Self.address(0) + UInt64(half), length: 2 * half),
            VirtioDriver.Buffer(address: Self.address(2) + UInt64(half), length: 4 * half),
        ] {
            driver.post(on: VirtioBalloon.Queue.reporting, writable: [buffer])
        }
        driver.notify(VirtioBalloon.Queue.reporting)
        device.drain()
        #expect(givenBack == [Self.address(3)])
        #expect(driver.used(on: VirtioBalloon.Queue.reporting).count == 3)
    }

    // ADR-0170: no memory is taken from the guest, whatever it puts in the balloon.
    @Test func returnsAnInflatedPageUntouched() {
        start()
        for queue in [VirtioBalloon.Queue.inflate, VirtioBalloon.Queue.deflate] {
            driver.post(on: queue, readable: [driver.buffer([0, 0, 4, 0])])
            driver.post(on: queue, writable: [Self.blocks(0)])
            driver.notify(queue)
            device.drain()
            #expect(driver.used(on: queue).count == 2)
        }
        #expect(givenBack.isEmpty)
    }

    @Test func aDriverWithoutReportingKeepsItsMemory() {
        start(features: VirtioPCIFunction.version1)
        driver.post(on: VirtioBalloon.Queue.linuxReporting, writable: [Self.blocks(0)])
        driver.notify(VirtioBalloon.Queue.linuxReporting)
        device.drain()
        #expect(givenBack.isEmpty)
        #expect(driver.used(on: VirtioBalloon.Queue.linuxReporting).count == 1)
    }

    // The guest waits for its buffers whatever the Mac says.
    @Test func aRefusedBlockStillEndsTheReport() {
        memory.answer.withLock { $0 = { _ in .refused("no memory") } }
        start()
        driver.post(on: VirtioBalloon.Queue.reporting, writable: [Self.blocks(0, count: 3)])
        driver.notify(VirtioBalloon.Queue.reporting)
        device.drain()
        #expect(givenBack.count == 3)
        #expect(driver.used(on: VirtioBalloon.Queue.reporting).count == 1)
        #expect(memory.failures.withLock { $0 }.isEmpty)
    }

    @Test func aLostBlockFailsTheMachine() {
        memory.answer.withLock { $0 = { _ in throw Memory.Lost() } }
        start()
        driver.post(on: VirtioBalloon.Queue.reporting, writable: [Self.blocks(0, count: 3)])
        driver.notify(VirtioBalloon.Queue.reporting)
        device.drain()
        #expect(givenBack.count == 1)
        #expect(memory.failures.withLock { $0 }.count == 1)
    }

    // Runs `body` with a report of 3 blocks under way, whose first block's replacement goes on once `ready` holds.
    func duringAReport(_ body: () -> Void, until ready: @escaping @Sendable () -> Bool) {
        let (began, goesOn) = (DispatchSemaphore(value: 0), DispatchSemaphore(value: 0))
        memory.answer.withLock {
            $0 = { [first = Self.address(0)] block in
                if block == first {
                    began.signal()
                    goesOn.wait()
                }
                return .returned
            }
        }
        start()
        driver.post(on: VirtioBalloon.Queue.reporting, writable: [Self.blocks(0, count: 3)])
        driver.notify(VirtioBalloon.Queue.reporting)
        began.wait()
        Thread.detachNewThread {
            while !ready() { usleep(1_000) }
            goesOn.signal()
        }
        body()
    }

    // After a reset the guest may use the reported pages again. The reset takes the lock after any block of the report.
    @Test func aResetEndsTheReport() {
        duringAReport({ driver.setCommon(0x14, 0, width: 1) }, until: { usleep(50_000) == 0 })
        let before = givenBack
        device.drain()
        #expect(givenBack == before)
        #expect(before.count == 3 || driver.usedIndex(on: VirtioBalloon.Queue.reporting) == 0)
    }

    @Test func aStopWaitsForOneBlock() {
        duringAReport({ device.stop() }, until: { [device] in device!.isEnding })
        #expect(givenBack == [Self.address(0)])
    }

    // A save waits for the block under way; the report's buffers go back with it, and their interrupt after.
    @Test func aSaveEndsTheReportAndARestoreGoesOn() throws {
        let queue = VirtioBalloon.Queue.reporting
        duringAReport({ device.quiesce() }, until: { [device] in device!.isEnding })
        #expect(givenBack == [Self.address(0)])
        #expect(driver.used(on: queue).count == 1)
        driver.post(on: queue, writable: [Self.blocks(5)])
        driver.notify(queue)
        device.drain()
        #expect(driver.used(on: queue).isEmpty, "a report waits while the machine is saved")
        let saved = device.capture()
        let restored = makeDevice()
        defer { restored.stop() }
        try restored.restore(saved)
        #expect(restored.capture() == saved)
        driver.takeUp(restored)
        restored.resume()
        restored.drain()
        #expect(givenBack == [Self.address(0), Self.address(5)])
        #expect(driver.used(on: queue).count == 1)
    }

    @Test func refusesAnotherDevicesState() {
        let other = makeDevice()
        defer { other.stop() }
        #expect(throws: HypervisorError.self) { try other.restore(.stateless) }
    }

    // After the entropy device; a machine whose disks fill the bus goes without.
    @Test func takesTheSlotAfterTheEntropyDevice() throws {
        func slots(_ disks: Int) -> PCISlots? {
            PCISlots(diskCount: disks, socket: true, console: true, entropy: true, balloon: true)
        }
        #expect(slots(2)?.entropy == 9 && slots(2)?.balloon == 10)
        #expect(slots(23)?.balloon == 31)
        let full = try #require(slots(24))
        #expect(full.entropy == 31 && full.balloon == nil)
        #expect(slots(25) == nil)
        #expect(PCISlots(diskCount: 2, socket: true, console: true, entropy: true)?.balloon == nil)
    }
}
