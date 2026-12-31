import Darwin
import Dispatch
import Foundation
import OSMatesApplication
import OSMatesDomain
import Synchronization

// The worker's side of a VPN Compatible run's network helper (ADR-0300): the guest's frames, and the connections the
// helper's listeners took. A helper that ends during the run gets a successor, which has the same addresses, so the
// guest keeps its lease and only its open connections end.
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

    public func stop() {
        let helper = state.withLock { state -> Helper? in
            defer { state.helper = nil }
            state.stopped = true
            state.readable = nil
            state.handlers = nil
            return state.helper
        }
        helper?.stop()
    }
}

enum HandoverMessage: Sendable {
    case listening(port: UInt16, ipv6: Bool)
    // The descriptor is the receiver's to close.
    case accepted(HostPeer, socket: Int32)

    static let size = 20

    // osmates-net's `message`: the kind, 4 or 6, the port in network order, and 16 bytes of address.
    init?(_ bytes: [UInt8], socket: Int32?) {
        guard bytes.count == Self.size, bytes[1] == 4 || bytes[1] == 6 else { return nil }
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
        Thread.detachNewThread { [handover] in
            while let next = Self.receive(from: handover.fileDescriptor) {
                if case .accepted = next { Self.confirm(on: handover.fileDescriptor) }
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
    private static func confirm(on socket: Int32) {
        var byte: UInt8 = 0
        while send(socket, &byte, 1, 0) < 0 && errno == EINTR {}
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
