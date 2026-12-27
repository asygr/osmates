import Foundation
import OSLog
import Synchronization

// VIRTIO 1.3, 5.5, with free page reporting alone: Linux tells which of its memory is free, and the Mac takes it back
// while the machine runs (ADR-0294). `num_pages` stays 0, so the driver never inflates: OSMates takes no memory from a
// guest (ADR-0170). The driver keeps the pages of a report aside until the device returns their buffers.
// A doorbell only schedules the work, which runs on a queue of the device's own.
final class VirtioBalloon: VirtioPCIFunction, StatefulDevice, @unchecked Sendable {
    // `scheduled` and `ending` guard themselves; `returned` and `isRefusalLogged` belong to `work`.

    // VIRTIO_BALLOON_F_REPORTING.
    static let reporting: UInt64 = 1 << 5
    // Linux wants room for a report of 32 blocks.
    static let queueSizes = [UInt16](repeating: 128, count: 5)

    // reporting_vq is queue 4 (5.5.2), but Linux gives it the first number free, 2 here. No queue past deflateq has
    // another use without its feature, so each one reports.
    enum Queue {
        static let inflate = 0
        static let deflate = 1
        static let linuxReporting = 2
        static let reporting = 4
    }

    typealias GiveBack = @Sendable (_ block: UInt64) throws -> GuestRAM.GivenBack

    private static let logger = Logger(subsystem: "com.osmates.OSMates", category: "hypervisor")
    private let giveBack: GiveBack
    private let failed: @Sendable (String) -> Void
    private let work = DispatchQueue(label: "com.osmates.hypervisor.virtio-balloon", qos: .utility)
    private let scheduled = Mutex(false)
    // A stop or a save waits. `deviceLock` is not fair: without this it could wait for the whole report.
    private let ending = Mutex(false)
    private var returned = 0
    private var isRefusalLogged = false

    // `failed` hears that the guest lost a block of its memory.
    init(
        memory: GuestMemory, giveBack: @escaping GiveBack, failed: @escaping @Sendable (String) -> Void,
        powerManaged: Bool = false, interruptLine: @escaping @Sendable (Bool) -> Void,
        sendMessage: @escaping @Sendable (UInt64, UInt32) -> Void
    ) {
        self.giveBack = giveBack
        self.failed = failed
        super.init(
            memory: memory, deviceType: 5, classCode: 0xFF_0000, features: Self.reporting,
            queueSizes: Self.queueSizes, powerManaged: powerManaged, interruptLine: interruptLine,
            sendMessage: sendMessage)
    }

    override func process(queue index: Int) {
        schedule()
    }

    override func driverReady() {
        schedule()
    }

    override func stop() {
        ending.withLock { $0 = true }
        super.stop()
        work.sync {
            guard returned > 0 else { return }
            Self.logger.notice("The guest gave back \(self.returned >> 20) MiB over the run (ADR-0294)")
            returned = 0
        }
    }

    var isEnding: Bool {
        ending.withLock { $0 }
    }

    // Waits for the passes scheduled so far.
    func drain() {
        work.sync {}
    }

    private func schedule() {
        let already = scheduled.withLock { scheduled in
            defer { scheduled = true }
            return scheduled
        }
        if !already { work.async { [weak self] in self?.pass() } }
    }

    // MARK: - Reports (5.5.6)

    private struct Buffers {
        var queue: Int
        var reports: Bool
        var chains: [Virtqueue.Chain]
    }

    private func pass() {
        while true {
            let taken = deviceLock.withLock { () -> (resets: Int, buffers: [Buffers])? in
                scheduled.withLock { $0 = false }
                guard isDriverReady, !isQuiesced else { return nil }
                do {
                    let buffers = try queues.indices.map { queue in
                        Buffers(
                            queue: queue,
                            reports: queue > Queue.deflate && negotiatedFeatures & Self.reporting != 0,
                            chains: try queues[queue].takeAvailable(from: memory))
                    }
                    return (resets, buffers.filter { !$0.chains.isEmpty })
                } catch {
                    needsReset()
                    return nil
                }
            }
            guard let taken, !taken.buffers.isEmpty else { return }
            for buffers in taken.buffers {
                if buffers.reports {
                    for block in buffers.chains.lazy.flatMap(\.writable).lazy.flatMap(Self.blocks) {
                        guard !isEnding, giveBack(block, since: taken.resets) else { break }
                    }
                }
                let completed = unlessReset(since: taken.resets) { () -> Bool in
                    complete(buffers.chains.map { ($0, 0) }, on: buffers.queue)
                    return true
                }
                guard completed == true else { return }
            }
        }
    }

    // The whole blocks in a buffer.
    static func blocks(in buffer: (address: UInt64, length: Int)) -> StrideTo<UInt64> {
        let block = GuestRAM.block
        let end = (buffer.address + UInt64(buffer.length)) / block * block
        return stride(from: (buffer.address + block - 1) / block * block, to: end, by: Int(block))
    }

    // With `deviceLock` held, as a guest may use the pages again once it reset the device. False ends the report's
    // work: its buffers may go back with their memory unchanged, so a save or a stop waits for one block at most.
    private func giveBack(_ block: UInt64, since resets: Int) -> Bool {
        unlessReset(since: resets) {
            guard !isQuiesced else { return false }
            do {
                switch try giveBack(block) {
                case .returned:
                    returned += Int(GuestRAM.block)
                case .nothing:
                    break
                case .refused(let error):
                    if !isRefusalLogged {
                        isRefusalLogged = true
                        Self.logger.notice(
                            "The Mac did not take back a free block of the guest's: \(error, privacy: .public) (ADR-0294)"
                        )
                    }
                }
                return true
            } catch {
                failed("the guest lost a block of its memory: \(error)")
                return false
            }
        } ?? false
    }

    // MARK: - Saved state (ADR-0064)

    struct SavedState: Codable, Equatable, Sendable {
        var transport: TransportState
    }

    // The report under way ends; the next one waits for `resume`.
    func quiesce() {
        ending.withLock { $0 = true }
        quiesceTransport()
        drain()
    }

    func resume() {
        ending.withLock { $0 = false }
        resumeTransport()
        schedule()
    }

    func capture() -> DeviceState {
        deviceLock.withLock { .balloon(SavedState(transport: capturedTransport())) }
    }

    func restore(_ saved: DeviceState) throws {
        let name = "the virtio balloon"
        guard case .balloon(let saved) = saved else { throw DeviceState.mismatch(name, saved) }
        try deviceLock.withLock { try restoreTransport(saved.transport, device: name) }
    }
}
