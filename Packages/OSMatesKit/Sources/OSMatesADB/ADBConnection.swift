import Darwin
import Foundation
import OSMatesApplication
import OSMatesDomain
import Synchronization

// adbd's side is untrusted: a message out of the protocol closes the connection, and each stream holds at most
// `window` and one message of bytes nobody read yet.
final class ADBConnection: Sendable {
    // The first that leaves the payload's checksum out; adbd has spoken it since Android 9.
    static let version: UInt32 = 0x0100_0001
    static let window = 1 << 20
    // Messages waiting for the guest to read them. A stream has one of data at a time, the rest are 28 bytes or a
    // service's name.
    static let maximumQueued = 4096
    // Services asked for and given up on, which adbd answers late or never.
    static let maximumAbandoned = 256

    struct Banner: Sendable {
        var maximumPayload: Int
        var features: Set<String>

        var delaysAcks: Bool { features.contains("delayed_ack") }
    }

    private struct State {
        var banner: Banner?
        var closure: ServiceError?
        var lastHeard: SuspendingClock.Instant?
        var streams: [UInt32: Watched<ADBStream.State>] = [:]
        var abandoned: Set<UInt32> = []
        var nextStream: UInt32 = 0
    }

    private let handle: FileHandle
    private let source: any DispatchSourceRead
    private let state = Watched(State())
    private let reader = Mutex(ADBPacketReader())
    private let queued = Atomic<Int>(0)
    private let writes = DispatchQueue(label: "com.osmates.OSMates.adb.writes")

    private init(_ handle: FileHandle) {
        self.handle = handle
        source = DispatchSource.makeReadSource(
            fileDescriptor: handle.fileDescriptor, queue: DispatchQueue(label: "com.osmates.OSMates.adb.reads"))
        source.setEventHandler { [weak self] in self?.readAvailable() }
        // Closed only once neither queue uses the descriptor.
        source.setCancelHandler { [writes, handle] in
            writes.async { try? handle.close() }
        }
        source.activate()
    }

    deinit {
        close()
    }

    static func connect(over handle: FileHandle, within limit: Duration, on deadline: GuestDeadline) async throws
        -> ADBConnection
    {
        // Without this, a write after the guest hangs up raises SIGPIPE and ends the worker and its machine.
        var on: Int32 = 1
        guard
            setsockopt(handle.fileDescriptor, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size)) == 0
        else {
            let reason = String(cString: strerror(errno))
            try? handle.close()
            throw ServiceError.guestAgentUnavailable("The connection cannot be configured: \(reason)")
        }
        let connection = ADBConnection(handle)
        let greeting = Data("host::features=shell_v2,stat_v2,delayed_ack".utf8)
        connection.post(
            ADBPacket(
                command: .connect, first: version, second: UInt32(ADBPacketReader.maximumPayload), payload: greeting))
        do {
            try await deadline.within(
                limit, orThrow: .guestAgentUnavailable("Android's adbd didn't answer within \(limit).")
            ) {
                _ = try await connection.state.wait { state -> Banner? in
                    if let closure = state.closure { throw closure }
                    return state.banner
                }
            }
        } catch {
            connection.close()
            throw error
        }
        return connection
    }

    var isConnected: Bool { state.read { $0.closure == nil } }
    var lastHeard: SuspendingClock.Instant? { state.read { $0.lastHeard } }
    var banner: Banner? { state.read { $0.banner } }

    func close() {
        close(because: .guestAgentUnavailable("The connection was closed."))
    }

    func violation(_ words: String) -> ServiceError {
        let error = ServiceError.guestAgentUnavailable(FailureReason("Android's adbd sent \(words)."))
        close(because: error)
        return error
    }

    func close(because reason: ServiceError) {
        let streams = state.update { state -> [Watched<ADBStream.State>]? in
            guard state.closure == nil else { return nil }
            state.closure = reason
            defer { state.streams = [:] }
            return Array(state.streams.values)
        }
        guard let streams else { return }
        // Shutting the socket down ends a write that a guest blocks by not reading.
        Darwin.shutdown(handle.fileDescriptor, SHUT_RDWR)
        source.cancel()
        for stream in streams {
            stream.update { $0.end(.lost(reason)) }
        }
    }

    // MARK: - Streams

    // Throws ADBStreamError.refused when adbd doesn't serve it.
    func open(_ service: String) async throws -> ADBStream {
        let name = Data(service.utf8) + [0]
        guard let banner, name.count <= banner.maximumPayload else {
            throw ServiceError.invalidGuestRequest("The request is longer than Android's adbd takes.")
        }
        let watched = Watched(ADBStream.State(delaysAcks: banner.delaysAcks))
        let id = try state.update { state -> Result<UInt32, ServiceError> in
            if let closure = state.closure { return .failure(closure) }
            repeat {
                state.nextStream &+= 1
            } while state.nextStream == 0 || state.streams[state.nextStream] != nil
            state.streams[state.nextStream] = watched
            return .success(state.nextStream)
        }.get()
        let stream = ADBStream(id: id, connection: self, state: watched, largestWrite: banner.maximumPayload)
        // With delayed acks an open names the bytes its sender takes before it acknowledges any; without, zero.
        post(
            ADBPacket(
                command: .open, first: id, second: banner.delaysAcks ? UInt32(Self.window) : 0, payload: name))
        try await stream.opened()
        return stream
    }

    fileprivate func forget(_ id: UInt32, peer: UInt32?) {
        let abandoned = state.update { state -> Int? in
            // The guest closed it, or the connection did.
            guard state.streams.removeValue(forKey: id) != nil else { return nil }
            if peer == nil { state.abandoned.insert(id) }
            return state.abandoned.count
        }
        guard let abandoned else { return }
        if let peer {
            post(ADBPacket(command: .close, first: id, second: peer))
        } else if abandoned > Self.maximumAbandoned {
            close(because: .guestAgentUnavailable("Android's adbd left \(abandoned) requests unanswered."))
        }
    }

    // `sent` runs once the message left, or the connection closed.
    func post(_ packet: ADBPacket, sent: @escaping @Sendable () -> Void = {}) {
        guard queued.add(1, ordering: .relaxed).newValue <= Self.maximumQueued else {
            queued.subtract(1, ordering: .relaxed)
            return close(because: .guestAgentUnavailable("Android's adbd stopped reading."))
        }
        writes.async { [weak self, handle] in
            defer {
                self?.queued.subtract(1, ordering: .relaxed)
                sent()
            }
            guard self?.isConnected == true else { return }
            do {
                try handle.write(contentsOf: packet.encoded)
            } catch {
                self?.close(because: .guestAgentUnavailable("The request could not be sent: \(error)"))
            }
        }
    }

    // MARK: - Messages

    private func readAvailable() {
        var bytes = Data(count: 128 * 1024)
        let count = bytes.withUnsafeMutableBytes { Darwin.read(handle.fileDescriptor, $0.baseAddress, $0.count) }
        if count < 0, errno == EINTR || errno == EAGAIN { return }
        guard count > 0 else {
            return close(because: .guestAgentUnavailable("The guest closed the connection."))
        }
        do {
            try reader.withLock { reader in
                reader.append(bytes.prefix(count))
                while let packet = try reader.next() {
                    try receive(packet)
                }
            }
        } catch let error as ADBProtocolError {
            _ = violation(error.words)
        } catch let error as ServiceError {
            close(because: error)
        } catch {
            close(because: .guestAgentUnavailable(FailureReason(error)))
        }
    }

    private func receive(_ packet: ADBPacket) throws {
        switch packet.command {
        case .authenticate:
            throw ServiceError.guestAgentUnavailable(
                "Android asks for adb authentication, which OSMates has no key for. Use an image whose adbd doesn't.")
        case .startTLS:
            throw ServiceError.guestAgentUnavailable("Android asks for adb over TLS, which OSMates doesn't speak.")
        case .connect:
            let banner = try Self.banner(of: packet)
            let isFirst = state.update { state in
                guard state.banner == nil else { return false }
                state.banner = banner
                state.lastHeard = .now
                return true
            }
            guard isFirst else { throw ADBProtocolError("a second greeting") }
        case .open:
            throw ADBProtocolError("a stream of its own, which nobody asked for")
        case .okay, .write, .close:
            try route(packet)
        }
    }

    private static func banner(of packet: ADBPacket) throws -> Banner {
        guard packet.first >= version else { throw ADBProtocolError("a protocol version older than Android 9's") }
        guard packet.second >= 4096 else { throw ADBProtocolError("a largest message of \(packet.second) bytes") }
        let text = String(decoding: packet.payload, as: UTF8.self)
        guard text.hasPrefix("device::") else {
            throw ADBProtocolError("a greeting that isn't a running Android's: \(GuestText.quoted(text))")
        }
        let features =
            text.dropFirst("device::".count).split(separator: ";")
            .first { $0.hasPrefix("features=") }?
            .dropFirst("features=".count).split { $0 == "," || $0 == "\0" }.map(String.init) ?? []
        guard features.contains("shell_v2") else { throw ADBProtocolError("a greeting without the shell_v2 feature") }
        return Banner(
            maximumPayload: min(Int(packet.second), ADBPacketReader.maximumPayload), features: Set(features))
    }

    private func route(_ packet: ADBPacket) throws {
        let id = packet.second
        let found = try state.update {
            state -> Result<(Watched<ADBStream.State>?, wasAbandoned: Bool), ADBProtocolError> in
            guard state.banner != nil else { return .failure(ADBProtocolError("a message before its greeting")) }
            state.lastHeard = .now
            let stream = packet.command == .close ? state.streams.removeValue(forKey: id) : state.streams[id]
            return .success((stream, state.abandoned.remove(id) != nil))
        }.get()
        guard let stream = found.0 else {
            // A message in flight as its stream closed is ignored; one that opens a stream given up on closes it.
            if found.wasAbandoned, packet.command == .okay {
                post(ADBPacket(command: .close, first: id, second: packet.first))
            }
            return
        }
        switch packet.command {
        case .okay:
            try stream.update { state in Result { () throws(ADBProtocolError) in try state.acknowledge(packet) } }.get()
        case .write:
            try stream.update { state in Result { () throws(ADBProtocolError) in try state.take(packet) } }.get()
        default:
            stream.update { $0.end(.closed) }
        }
    }
}

enum ADBStreamError: Error {
    case refused
    // The guest's side ended the stream, which adb can't do for one direction alone.
    case closed
}

// One service of adbd. Dropping it closes it.
final class ADBStream: Sendable {
    enum End: Sendable {
        case closed
        case lost(ServiceError)
    }

    struct State: Sendable {
        let delaysAcks: Bool
        private(set) var peer: UInt32?
        private(set) var credit = 0
        fileprivate(set) var isSending = false
        fileprivate(set) var received = Data()
        fileprivate(set) var owesAck = false
        private(set) var end: End?

        init(delaysAcks: Bool) {
            self.delaysAcks = delaysAcks
        }

        mutating func end(_ end: End) {
            self.end = self.end ?? end
        }

        // An OKAY opens the stream and lets the host send: the bytes it names with delayed acks, else one message.
        mutating func acknowledge(_ packet: ADBPacket) throws(ADBProtocolError) {
            guard packet.first != 0, peer == nil || peer == packet.first else {
                throw ADBProtocolError("an acknowledgment of another stream")
            }
            peer = packet.first
            guard delaysAcks else {
                credit = ADBPacketReader.maximumPayload
                return
            }
            guard packet.payload.count == 4 else {
                throw ADBProtocolError("an acknowledgment of \(packet.payload.count) bytes")
            }
            let bytes = packet.payload.littleEndian(UInt32.self, at: 0)
            guard bytes <= Int32.max else { throw ADBProtocolError("an acknowledgment of too many bytes") }
            credit = min(credit + Int(bytes), Int(Int32.max))
        }

        mutating func take(_ packet: ADBPacket) throws(ADBProtocolError) {
            guard let peer, peer == packet.first else { throw ADBProtocolError("data of another stream") }
            // The sender goes on while any of the window is left, so its last message may pass it.
            guard delaysAcks ? received.count < ADBConnection.window : !owesAck else {
                throw ADBProtocolError("more data than the host asked for")
            }
            received.append(packet.payload)
            owesAck = !delaysAcks
        }

        mutating func startSending(_ wanted: Int, largest: Int) throws -> Int? {
            switch end {
            case .closed: throw ADBStreamError.closed
            case .lost(let error): throw error
            case nil: break
            }
            guard credit > 0, !isSending else { return nil }
            let count = min(wanted, credit, largest)
            credit = delaysAcks ? credit - count : 0
            isSending = true
            return count
        }
    }

    private let id: UInt32
    private let connection: ADBConnection
    private let state: Watched<State>
    let largestWrite: Int

    fileprivate init(id: UInt32, connection: ADBConnection, state: Watched<State>, largestWrite: Int) {
        self.id = id
        self.connection = connection
        self.state = state
        self.largestWrite = largestWrite
    }

    deinit {
        close()
    }

    func close() {
        let peer = state.update { state in
            state.end(.closed)
            return state.peer
        }
        connection.forget(id, peer: peer)
    }

    fileprivate func opened() async throws {
        try await state.wait { state -> Void? in
            if case .lost(let error) = state.end { throw error }
            if state.peer != nil { return () }
            if state.end != nil { throw ADBStreamError.refused }
            return nil
        }
    }

    // What came, at most `limit` bytes; nil at the stream's end. The guest sends more only as this is called.
    func read(upTo limit: Int = .max) async throws -> Data? {
        while true {
            let (data, peer, acknowledged) = try await state.wait { state -> (Data?, UInt32?, Int?)? in
                if state.received.isEmpty, !state.owesAck || state.end != nil {
                    switch state.end {
                    case .closed: return (nil, nil, nil)
                    case .lost(let error): throw error
                    case nil: return nil
                    }
                }
                let data = Data(state.received.prefix(limit))
                state.received = data.count == state.received.count ? Data() : Data(state.received.dropFirst(limit))
                guard state.end == nil, state.delaysAcks || state.received.isEmpty else { return (data, nil, nil) }
                state.owesAck = false
                return (data, state.peer, state.delaysAcks ? data.count : 0)
            }
            if let peer, let acknowledged {
                var payload = Data()
                if acknowledged > 0 { payload.append(littleEndian: UInt32(acknowledged)) }
                connection.post(ADBPacket(command: .okay, first: id, second: peer, payload: payload))
            }
            // Without delayed acks an empty message asks for its acknowledgment alone.
            if let data, data.isEmpty { continue }
            return data
        }
    }

    func read(exactly count: Int) async throws -> Data {
        var data = Data()
        while data.count < count {
            guard let more = try await read(upTo: count - data.count) else { throw ADBStreamError.closed }
            data.append(more)
        }
        return data
    }

    // Returns once the guest has room for the last of it.
    func write(_ data: Data) async throws {
        var rest = data[...]
        while !rest.isEmpty {
            let wanted = rest.count
            let (count, peer) = try await state.wait { state -> (Int, UInt32)? in
                guard let peer = state.peer else { return nil }
                return try state.startSending(wanted, largest: largestWrite).map { ($0, peer) }
            }
            let packet = ADBPacket(command: .write, first: id, second: peer, payload: Data(rest.prefix(count)))
            connection.post(packet) { [state] in state.update { $0.isSending = false } }
            rest = rest.dropFirst(count)
        }
    }
}
