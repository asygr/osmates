import Darwin
import Dispatch
import Foundation
import OSMatesApplication
import OSMatesDomain
import Synchronization

// The worker's side of a VPN Compatible run's network helper (ADR-0300): the guest's frames, and the connections the
// helper's listeners took. A helper that ends during the run gets a successor, which has the same addresses, so the
// guest keeps its lease and only its open connections end. With a proxy, the worker opens its own connections for the
// guest through the helper too (ADR-0301).
public final class HelperNetwork: Sendable {
    public typealias Launch = @Sendable () async throws -> LaunchedNetworkHelper

    static let sendRetries = 50
    static let sendRetryInterval: useconds_t = 200

    private struct Handlers {
        var listening: @Sendable (_ port: UInt16, _ ipv6: Bool) -> Void
        var accepted: @Sendable (any HostStream) -> Void
    }

    private struct State {
        var helper: Helper?
        var readable: (@Sendable () -> Void)?
        var handlers: Handlers?
        var ports: [Bool: UInt16] = [:]
        // What is wrong with the proxy; nil while it answers, and until a helper says.
        var proxyProblem: ProxyProblem?
        var proxyFollower: (@Sendable (ProxyProblem?) -> Void)?
        var takenAt = ContinuousClock.now
        // Launches since a helper last ran for `settled`.
        var attempts = 0
        var stopped = false
    }

    private let launch: Launch
    private let log: @Sendable (String) -> Void
    private let retries: [Duration]
    private let settled: Duration
    private let state = Mutex(State())

    private init(
        launch: @escaping Launch, retries: [Duration], settled: Duration, log: @escaping @Sendable (String) -> Void
    ) {
        self.launch = launch
        self.retries = retries
        self.settled = settled
        self.log = log
    }

    public static func start(
        retries: [Duration] = [.zero, .seconds(1), .seconds(2), .seconds(5), .seconds(15)],
        settled: Duration = .seconds(30), log: @escaping @Sendable (String) -> Void = { _ in }, launch: @escaping Launch
    ) async throws -> HelperNetwork {
        let network = HelperNetwork(launch: launch, retries: retries, settled: settled, log: log)
        network.take(try await launch())
        return network
    }

    deinit {
        state.withLock { $0.helper }?.stop()
    }

    private func take(_ launched: LaunchedNetworkHelper) {
        let helper = Helper(launched)
        let taken = state.withLock { state -> Bool in
            guard !state.stopped else { return false }
            state.helper = helper
            state.ports = [:]
            state.takenAt = .now
            return true
        }
        guard taken else { return helper.stop() }
        helper.follow(
            readable: { [weak self] in self?.state.withLock { $0.readable }?() },
            message: { [weak self, weak helper] in self?.handle($0, from: helper) },
            ended: { [weak self, weak helper] in self?.ended(helper) })
        if state.withLock({ $0.readable != nil }) { helper.listen(true) }
    }

    private func handle(_ message: HandoverMessage, from helper: Helper?) {
        switch message {
        case .listening(let port, let ipv6):
            let handlers = state.withLock { state -> Handlers? in
                guard state.helper === helper else { return nil }
                state.ports[ipv6] = port
                return state.handlers
            }
            handlers?.listening(port, ipv6)
        case .accepted(let peer, let socket):
            Sockets.configure(socket)
            Sockets.setNonBlocking(socket)
            let stream = DescriptorStream(descriptor: socket, peer: peer)
            guard let handlers = state.withLock({ $0.handlers }) else { return stream.close(reset: true) }
            handlers.accepted(stream)
        case .proxy(let problem):
            let follower = state.withLock { state -> (@Sendable (ProxyProblem?) -> Void)? in
                guard state.helper === helper, state.proxyProblem != problem else { return nil }
                state.proxyProblem = problem
                return state.proxyFollower
            }
            follower?(problem)
        case .held:
            helper?.held()
        }
    }

    private func ended(_ helper: Helper?) {
        let replaces = state.withLock { state -> Bool in
            guard let helper, state.helper === helper, !state.stopped else { return false }
            state.helper = nil
            if .now - state.takenAt >= settled { state.attempts = 0 }
            return true
        }
        guard replaces else { return }
        log("The network helper ended; its successor is starting.")
        Task { [weak self, launch, retries, log] in
            while let network = self, !network.state.withLock({ $0.stopped }) {
                let attempt = network.state.withLock { state in
                    defer { state.attempts += 1 }
                    return state.attempts
                }
                try? await Task.sleep(for: retries[min(attempt, retries.count - 1)])
                do {
                    return network.take(try await launch())
                } catch {
                    if attempt == 0 { log("The network helper did not start again: \(error)") }
                }
            }
        }
    }

    // MARK: - Frames

    // A frame the helper has no room for waits up to 10 ms and is then lost, as on a full link.
    public func write(_ frames: [UnsafeRawBufferPointer]) {
        guard let helper = state.withLock({ $0.helper }) else { return }
        for frame in frames {
            for _ in 0..<Self.sendRetries {
                if send(helper.frames.fileDescriptor, frame.baseAddress, frame.count, MSG_DONTWAIT) >= 0 { break }
                guard errno == ENOBUFS || errno == EAGAIN || errno == EINTR else { return }
                usleep(Self.sendRetryInterval)
            }
        }
    }

    public func read(into buffers: [UnsafeMutableRawBufferPointer]) -> [Int] {
        guard let helper = state.withLock({ $0.helper }) else { return [] }
        var lengths: [Int] = []
        for buffer in buffers {
            let length = recv(helper.frames.fileDescriptor, buffer.baseAddress, buffer.count, MSG_DONTWAIT)
            guard length > 0 else {
                if length < 0, errno == EAGAIN || errno == EINTR { break }
                return lengths
            }
            lengths.append(length)
        }
        helper.arm()
        return lengths
    }

    public func onReadable(_ handler: (@Sendable () -> Void)?) {
        let helper = state.withLock { state -> Helper? in
            state.readable = handler
            return state.helper
        }
        helper?.listen(handler != nil)
    }

    // MARK: - Listeners

    public func follow(
        listening: @escaping @Sendable (_ port: UInt16, _ ipv6: Bool) -> Void,
        accepted: @escaping @Sendable (any HostStream) -> Void
    ) {
        let ports = state.withLock { state in
            state.handlers = Handlers(listening: listening, accepted: accepted)
            return state.ports
        }
        for (ipv6, port) in ports { listening(port, ipv6) }
    }

    public func unfollow() {
        state.withLock { $0.handlers = nil }
    }

    // MARK: - Proxy

    // Each change of what is wrong with the proxy, and what is now.
    public func followProxy(_ follower: @escaping @Sendable (ProxyProblem?) -> Void) {
        let problem = state.withLock { state in
            state.proxyFollower = follower
            return state.proxyProblem
        }
        follower(problem)
    }

    // A connection of the worker's own through the proxy, which ends at once when the proxy opens none.
    public func connect(to address: IPAddress, port: UInt16) -> (any HostStream)? {
        guard let helper = state.withLock({ $0.helper }) else { return nil }
        var ends: [Int32] = [-1, -1]
        guard socketpair(AF_UNIX, SOCK_STREAM, 0, &ends) == 0 else { return nil }
        ends.forEach(Sockets.configure)
        guard helper.open(address, port: port, through: FileHandle(fileDescriptor: ends[1], closeOnDealloc: true))
        else {
            close(ends[0])
            return nil
        }
        Sockets.setNonBlocking(ends[0])
        return DescriptorStream(descriptor: ends[0], peer: HostPeer(address: address, port: port))
    }

    public func stop() {
        let helper = state.withLock { state -> Helper? in
            defer { state.helper = nil }
            state.stopped = true
            state.readable = nil
            state.handlers = nil
            state.proxyFollower = nil
            return state.helper
        }
        helper?.stop()
    }
}

enum HandoverMessage: Sendable {
    case listening(port: UInt16, ipv6: Bool)
    // The descriptor is the receiver's to close.
    case accepted(HostPeer, socket: Int32)
    case proxy(ProxyProblem?)
    // The helper holds the oldest socket sent with a request of the worker's.
    case held

    static let size = 20

    // osmates-net's `message`: the kind, 4 or 6, the port in network order, and 16 bytes of address.
    init?(_ bytes: [UInt8], socket: Int32?) {
        guard bytes.count == Self.size else { return nil }
        switch (bytes[0], socket) {
        case (2, nil):
            guard bytes[1] <= 3 else { return nil }
            self = .proxy(bytes[1] == 0 ? nil : ProxyProblem.allCases[Int(bytes[1]) - 1])
            return
        case (3, nil):
            self = .held
            return
        default: break
        }
        guard bytes[1] == 4 || bytes[1] == 6 else { return nil }
        let ipv6 = bytes[1] == 6
        let port = UInt16(bytes[2]) << 8 | UInt16(bytes[3])
        switch (bytes[0], socket) {
        case (0, nil):
            self = .listening(port: port, ipv6: ipv6)
        case (1, let socket?):
            let address: IPAddress?
            if ipv6 {
                address = IPv6Address(bytes: Array(bytes[4...])).map(IPAddress.ipv6)
            } else {
                address = .ipv4(IPv4Address(bytes[4..<8].reduce(0) { $0 << 8 | UInt32($1) }))
            }
            guard let address else { return nil }
            self = .accepted(HostPeer(address: address, port: port), socket: socket)
        default:
            return nil
        }
    }

    // osmates-net's `dial`: 1, then as above.
    static func opening(_ address: IPAddress, port: UInt16) -> [UInt8] {
        let (family, octets): (UInt8, [UInt8]) =
            switch address {
            case .ipv4(let address): (4, address.octets + [UInt8](repeating: 0, count: 12))
            case .ipv6(let address): (6, address.bytes)
            }
        return [1, family, UInt8(port >> 8), UInt8(port & 0xFF)] + octets
    }
}

// One helper's sockets, until it ends or the network stops.
private final class Helper: Sendable {
    private struct Readiness {
        // Dispatch sources are not Sendable; this one is used under the lock only.
        var source: any DispatchSourceProtocol
        var armed = false
        var wanted = false
        var cancelled = false
    }

    let frames: FileHandle
    private let handover: FileHandle
    private let readiness: Mutex<Readiness>
    // The ends sent and not yet held, oldest first: macOS can shut down a socket whose only reference is a message on
    // its way. The lock also keeps what this side writes whole.
    private let sent = Mutex<[FileHandle]>([])

    init(_ launched: LaunchedNetworkHelper) {
        frames = launched.frames
        handover = launched.handover
        let source = DispatchSource.makeReadSource(
            fileDescriptor: launched.frames.fileDescriptor,
            queue: DispatchQueue(label: "com.osmates.OSMates.network.frames", qos: .userInitiated))
        // The descriptor stays open for as long as Dispatch uses it.
        source.setCancelHandler { [frames = launched.frames] in _ = frames }
        source.activate()
        source.suspend()
        readiness = Mutex(Readiness(source: source))
    }

    func follow(
        readable: @escaping @Sendable () -> Void, message: @escaping @Sendable (HandoverMessage) -> Void,
        ended: @escaping @Sendable () -> Void
    ) {
        readiness.withLock { state in
            state.source.setEventHandler { [weak self] in
                self?.disarm()
                readable()
            }
        }
        Thread.detachNewThread { [weak self, handover] in
            while let next = Self.receive(from: handover.fileDescriptor) {
                if case .accepted = next { self?.confirm() }
                message(next)
            }
            ended()
        }
    }

    // The source fires once and then waits for the next read, however long the frames wait.
    private func disarm() {
        readiness.withLock { state in
            guard state.armed, !state.cancelled else { return }
            state.armed = false
            state.source.suspend()
        }
    }

    func arm() {
        readiness.withLock { state in
            guard state.wanted, !state.armed, !state.cancelled else { return }
            state.armed = true
            state.source.resume()
        }
    }

    func listen(_ wanted: Bool) {
        readiness.withLock { $0.wanted = wanted }
        wanted ? arm() : disarm()
    }

    func stop() {
        readiness.withLock { state in
            guard !state.cancelled else { return }
            state.cancelled = true
            // A suspended source would never run its cancel handler.
            if !state.armed { state.source.resume() }
            state.source.cancel()
        }
        shutdown(handover.fileDescriptor, SHUT_RDWR)
        shutdown(frames.fileDescriptor, SHUT_RDWR)
    }

    deinit {
        stop()
    }

    // The helper keeps its own copy of the socket until this byte.
    private func confirm() {
        sent.withLock { _ in
            var byte: UInt8 = 0
            while send(handover.fileDescriptor, &byte, 1, 0) < 0 && errno == EINTR {}
        }
    }

    func open(_ address: IPAddress, port: UInt16, through end: FileHandle) -> Bool {
        sent.withLock { sent in
            guard Self.pass(HandoverMessage.opening(address, port: port), with: end.fileDescriptor, to: handover)
            else { return false }
            sent.append(end)
            return true
        }
    }

    func held() {
        sent.withLock { sent in
            if !sent.isEmpty { sent.removeFirst() }
        }
    }

    private static func pass(_ bytes: [UInt8], with descriptor: Int32, to handover: FileHandle) -> Bool {
        let header = (MemoryLayout<cmsghdr>.size + 3) & ~3
        var control = [UInt8](repeating: 0, count: header + MemoryLayout<Int32>.size)
        let rights = cmsghdr(
            cmsg_len: socklen_t(control.count), cmsg_level: SOL_SOCKET, cmsg_type: SCM_RIGHTS)
        var bytes = bytes
        return control.withUnsafeMutableBytes { control in
            control.storeBytes(of: rights, as: cmsghdr.self)
            control.storeBytes(of: descriptor, toByteOffset: header, as: Int32.self)
            return bytes.withUnsafeMutableBytes { bytes in
                var vector = iovec(iov_base: bytes.baseAddress, iov_len: bytes.count)
                return withUnsafeMutablePointer(to: &vector) { vector in
                    var message = msghdr(
                        msg_name: nil, msg_namelen: 0, msg_iov: vector, msg_iovlen: 1,
                        msg_control: control.baseAddress, msg_controllen: socklen_t(control.count), msg_flags: 0)
                    var written: Int
                    // A helper that reads no more refuses the connection: the lock waits for nothing.
                    repeat {
                        written = sendmsg(handover.fileDescriptor, &message, MSG_DONTWAIT)
                    } while written < 0 && errno == EINTR
                    return written == bytes.count
                }
            }
        }
    }

    // Nil at the stream's end, and for what no helper sends.
    private static func receive(from socket: Int32) -> HandoverMessage? {
        let header = (MemoryLayout<cmsghdr>.size + 3) & ~3
        var control = [UInt8](repeating: 0, count: header + MemoryLayout<Int32>.size)
        var bytes = [UInt8](repeating: 0, count: HandoverMessage.size)
        var descriptor: Int32?
        let received = control.withUnsafeMutableBytes { control in
            bytes.withUnsafeMutableBytes { bytes -> Int in
                var vector = iovec(iov_base: bytes.baseAddress, iov_len: bytes.count)
                return withUnsafeMutablePointer(to: &vector) { vector -> Int in
                    var message = msghdr(
                        msg_name: nil, msg_namelen: 0, msg_iov: vector, msg_iovlen: 1,
                        msg_control: control.baseAddress, msg_controllen: socklen_t(control.count), msg_flags: 0)
                    var result: Int
                    repeat { result = recvmsg(socket, &message, MSG_WAITALL) } while result < 0 && errno == EINTR
                    if result > 0, Int(message.msg_controllen) >= control.count,
                        let rights = control.baseAddress?.load(as: cmsghdr.self), rights.cmsg_level == SOL_SOCKET,
                        rights.cmsg_type == SCM_RIGHTS
                    {
                        descriptor = control.loadUnaligned(fromByteOffset: header, as: Int32.self)
                    }
                    return result
                }
            }
        }
        let message = received == bytes.count ? HandoverMessage(bytes, socket: descriptor) : nil
        if message == nil, let descriptor { close(descriptor) }
        return message
    }
}
