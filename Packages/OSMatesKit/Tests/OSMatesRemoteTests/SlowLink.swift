import Darwin
import Foundation
import OSMatesScreenWire
import Synchronization

// A slow, long link between two loopback sockets: a queue of `room` bytes served at `rate` bits a second, then a fixed
// delay. TCP ends on both of its sides, so it shows no loss and no retransmission.
final class SlowLink: Sendable {
    private struct State {
        var rate: Double
        var listening: Int32
        var wires: [Wire] = []
        var peak = 0
    }

    private final class Pipe: @unchecked Sendable {
        let changed = NSCondition()
        var packets: [(due: Double, bytes: [UInt8])] = []
        var first = 0
        var isClosed = false
    }

    // A connection's two sockets, closed once no thread uses their numbers.
    private final class Wire: Sendable {
        let near: Int32
        let far: Int32

        init(_ near: Int32, _ far: Int32) { (self.near, self.far) = (near, far) }

        deinit { for side in [near, far] { Darwin.close(side) } }

        func end() { for side in [near, far] { shutdown(side, SHUT_RDWR) } }
    }

    let port: Int
    private let delay: Double
    private let room: Int
    private let state: Mutex<State>

    init(to port: Int, rate: Double, roundTrip: Double, room: Int = 1 << 20) throws {
        (delay, self.room) = (roundTrip / 2, room)
        let listening = socket(AF_INET, SOCK_STREAM, 0)
        var address = Self.address(0)
        guard Self.with(&address, { bind(listening, $0, $1) }) == 0, listen(listening, 4) == 0 else {
            throw POSIXError(.EADDRNOTAVAIL)
        }
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { _ = getsockname(listening, $0, &length) }
        }
        self.port = Int(UInt16(bigEndian: address.sin_port))
        state = Mutex(State(rate: rate, listening: listening))
        Self.thread { [self] in
            while true {
                let near = accept(listening, nil, nil)
                guard near >= 0 else { return }
                let far = socket(AF_INET, SOCK_STREAM, 0)
                var target = Self.address(UInt16(port))
                _ = Self.with(&target) { connect(far, $0, $1) }
                for side in [near, far] {
                    var (one, small) = (Int32(1), Int32(32 << 10))
                    setsockopt(side, IPPROTO_TCP, TCP_NODELAY, &one, 4)
                    setsockopt(side, SOL_SOCKET, SO_NOSIGPIPE, &one, 4)
                    setsockopt(side, SOL_SOCKET, SO_RCVBUF, &small, 4)
                }
                let wire = Wire(near, far)
                state.withLock { $0.wires.append(wire) }
                carry(wire, isDown: false)
                carry(wire, isDown: true)
            }
        }
    }

    var rate: Double {
        get { state.withLock { $0.rate } }
        set { state.withLock { $0.rate = newValue } }
    }

    // The most bytes that waited on their way to the viewer.
    var peak: Int { state.withLock { $0.peak } }

    func stop() {
        state.withLock { state in
            Darwin.close(state.listening)
            for wire in state.wires { wire.end() }
            state.wires = []
        }
    }

    private func carry(_ wire: Wire, isDown: Bool) {
        let pipe = Pipe()
        Self.thread { [self] in
            var free = ScreenClock.seconds
            var buffer = [UInt8](repeating: 0, count: 1448)
            while true {
                let count = read(isDown ? wire.far : wire.near, &buffer, buffer.count)
                guard count > 0 else { break }
                let (now, rate) = (ScreenClock.seconds, rate)
                free = max(free, now) + Double(count + 52) * 8 / rate
                pipe.changed.withLock {
                    pipe.packets.append((free + delay, Array(buffer[..<count])))
                    pipe.changed.signal()
                }
                let queued = Int((free - now) * rate / 8)
                if isDown { state.withLock { $0.peak = max($0.peak, queued) } }
                // Full: the sender's TCP waits until a packet has left.
                if queued > room { Self.wait(until: now + Double(queued - room) * 8 / rate) }
            }
            pipe.changed.withLock {
                pipe.isClosed = true
                pipe.changed.signal()
            }
        }
        Self.thread {
            let to = isDown ? wire.near : wire.far
            while true {
                let packet = pipe.changed.withLock { () -> (due: Double, bytes: [UInt8])? in
                    while pipe.first == pipe.packets.count, !pipe.isClosed { pipe.changed.wait() }
                    guard pipe.first < pipe.packets.count else { return nil }
                    defer {
                        pipe.first += 1
                        if pipe.first > 4096 {
                            pipe.packets.removeFirst(pipe.first)
                            pipe.first = 0
                        }
                    }
                    return pipe.packets[pipe.first]
                }
                guard let packet else { break }
                Self.wait(until: packet.due)
                var sent = 0
                while sent < packet.bytes.count {
                    let count = packet.bytes.withUnsafeBytes {
                        write(to, $0.baseAddress?.advanced(by: sent), $0.count - sent)
                    }
                    guard count > 0 else { return }
                    sent += count
                }
            }
            shutdown(isDown ? wire.near : wire.far, SHUT_WR)
        }
    }

    private static func wait(until time: Double) {
        let left = time - ScreenClock.seconds
        if left > 0 { usleep(UInt32(left * 1e6)) }
    }

    private static func thread(_ body: @escaping @Sendable () -> Void) {
        let thread = Thread(block: body)
        thread.qualityOfService = .userInteractive
        thread.start()
    }

    private static func address(_ port: UInt16) -> sockaddr_in {
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        return address
    }

    private static func with(
        _ address: inout sockaddr_in, _ body: (UnsafePointer<sockaddr>, socklen_t) -> Int32
    ) -> Int32 {
        withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                body($0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
    }
}
