@testable import OSMatesHypervisor

// The chains a target posted and the device has not returned, and what it may say of each when it does. While every
// chain fits its ring the entries can be told apart; a target that lets the guest write its rings stops trusting them.
final class VirtioLedger {
    struct Posted {
        var writable: [VirtioDriver.Buffer]
        var descriptors: Int
        var room: Int { writable.reduce(0) { $0 + $1.length } }
    }

    private let name: String
    private let driving: VirtioFuzz.Driving
    private var posted: [Int: [UInt16: Posted]] = [:]
    private var hasStarted = false
    private(set) var isTrusted = true

    init(name: String, driving: VirtioFuzz.Driving) {
        self.name = name
        self.driving = driving
    }

    var outstanding: Int { posted.values.reduce(0) { $0 + $1.count } }

    // Only the first set-up and notifications keep the rings as the driver wrote them.
    func note(_ operation: VirtioFuzz.Common) {
        switch operation {
        case .start where !hasStarted: hasStarted = true
        case .notify: break
        default: isTrusted = false
        }
    }

    // False when the chain would not fit the ring, as no driver posts it, or the heap.
    func post(
        on queue: Int, readable: [[UInt8]], writable: [Int], indirect: Bool,
        prepare: ([VirtioDriver.Buffer]) -> Void = { _ in }
    ) -> Bool {
        let driver = driving.driver
        let readable = readable.filter { !$0.isEmpty }
        let bytes = readable.reduce(0) { $0 + $1.count + 16 } + writable.reduce(0) { $0 + $1 + 16 }
        let descriptors = indirect ? 1 : readable.count + writable.count
        guard queue < driving.queues, let device = driving.device, !readable.isEmpty || !writable.isEmpty,
            bytes + 1024 <= driver.available
        else { return false }
        if isTrusted {
            let size = device.deviceLock.withLock { Int(device.queues[queue].size) }
            let taken = posted[queue, default: [:]].values.reduce(0) { $0 + $1.descriptors }
            guard taken + descriptors <= size else { return false }
        }
        let rooms = writable.map(driver.room)
        prepare(rooms)
        let head = driver.post(on: queue, readable: readable.map(driver.buffer), writable: rooms, indirect: indirect)
        posted[queue, default: [:]][head] = Posted(writable: rooms, descriptors: descriptors)
        return true
    }

    // What the device returned on `queue` since the last call, each once and with no more than its room.
    func returned(on queue: Int) -> [(chain: Posted, written: Int)] {
        guard isTrusted, queue < driving.queues, let device = driving.device else { return [] }
        return device.deviceLock.withLock { driving.driver.used(on: queue) }.map { head, written in
            guard let chain = posted[queue]?.removeValue(forKey: head) else {
                fatalError("\(name): queue \(queue) returned chain \(head), which it does not have")
            }
            guard written <= chain.room else {
                fatalError("\(name): \(written) bytes in a chain of \(chain.room)")
            }
            return (chain, written)
        }
    }

    func bytes(of chain: Posted, count: Int) -> [UInt8] {
        Array(chain.writable.flatMap { driving.driver.read($0) }.prefix(count))
    }
}
