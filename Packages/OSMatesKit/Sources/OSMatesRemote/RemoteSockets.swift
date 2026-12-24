import Crypto
import Foundation
import NIOCore
import OSMatesApplication
import OSMatesDomain
import OSMatesRemoteProtocol
import OSMatesScreenWire

// What a socket's client talks to: a screen's worker, or a machine's SSH port.
enum SocketBehind: Sendable {
    case screen(any ViewChannel)
    case terminal(TerminalStream)

    var subprotocol: String {
        switch self {
        case .screen: ScreenWire.subprotocol
        case .terminal: TerminalWire.subprotocol
        }
    }

    func close() {
        switch self {
        case .screen(let worker): worker.close()
        case .terminal(let stream): stream.close()
        }
    }
}

// An open WebSocket of this API.
protocol RemoteSocket: AnyObject, Sendable {
    func start() throws
    // Nothing the client sent reaches the machine once this returns.
    func end(_ close: ScreenClose)
    func hasClosed() async
}

// The remote API's WebSockets: the tickets not used yet, each with what it opened behind it, and those that are open
// (docs/remote-protocol.md section 5).
final class RemoteSockets: Sendable {
    struct Ticket: Sendable {
        var path: String
        var subprotocol: String
        var expiresAt: Date
    }

    struct Terminals: Sendable {
        var opener: any DeviceTerminalOpener
        var stream: @Sendable (FileHandle) throws -> any HostStream
        // Tells osmatesd that one is over.
        var closed: @Sendable (UUID) async -> Void
    }

    private struct Waiting {
        var device: RemoteDeviceID
        var machine: String
        var behind: SocketBehind
        var expiry: Task<Void, Never>
    }

    private struct Open {
        weak var socket: (any RemoteSocket)?
    }

    static let lifetime = Duration.seconds(30)
    private static let prefix = "/v1/sockets/"

    private let screens: any DeviceScreenOpener
    private let channel: @Sendable (FileHandle) -> any ViewChannel
    private let terminals: Terminals?
    private let lifetime: Duration
    let timing: ScreenSocket.Timing
    private let state = Shared((paired: Set<RemoteDeviceID>(), waiting: [String: Waiting](), open: [Open]()))

    init(
        screens: any DeviceScreenOpener, terminals: Terminals? = nil, lifetime: Duration = RemoteSockets.lifetime,
        timing: ScreenSocket.Timing = ScreenSocket.Timing(),
        channel: @escaping @Sendable (FileHandle) -> any ViewChannel
    ) {
        self.screens = screens
        self.terminals = terminals
        self.lifetime = lifetime
        self.timing = timing
        self.channel = channel
    }

    // `run` is the admitted request's. What is behind the socket opens now, so every reason against it is told here,
    // and it ends with a ticket nobody uses. A device that asks again didn't get the one before.
    func screen(of machine: String, for device: RemoteDeviceID, run: UUID) async throws -> Ticket {
        drop { waiting in
            guard case .screen = waiting.behind else { return false }
            return waiting.device == device && waiting.machine == machine
        }
        let worker = channel(try await screens.openScreen(of: machine, run: run))
        return try ticket(for: machine, as: device, .screen(worker))
    }

    func terminal(
        in machine: String, for device: RemoteDeviceID, key: String, run: UUID
    ) async throws -> (ticket: Ticket, terminal: DeviceTerminal) {
        guard let terminals else {
            throw ProblemError(503, .serviceUnavailable, "This Mac serves no terminals.", fields: [(.retryAfter, "5")])
        }
        let (reply, handle) = try await terminals.opener.openTerminal(in: machine, key: key, run: run)
        switch reply {
        case .terminal(let terminal):
            let closed = { @Sendable in _ = Task { await terminals.closed(terminal.id) } }
            guard let handle, let stream = try? terminals.stream(handle) else {
                closed()
                throw RemoteOperations.otherReply
            }
            let behind = SocketBehind.terminal(TerminalStream(stream, closed: closed))
            return (try ticket(for: machine, as: device, behind), terminal)
        case .refused(let reason): throw ProblemError(reason)
        case .problem(let problem): throw ProblemError(problem)
        default: throw RemoteOperations.otherReply
        }
    }

    private func ticket(for machine: String, as device: RemoteDeviceID, _ behind: SocketBehind) throws -> Ticket {
        let id = SymmetricKey(size: .bits256).withUnsafeBytes { $0.hexText }
        let expiresAt = Date.now + lifetime / .seconds(1)
        let expiry = Task { [weak self, lifetime] in
            try? await Task.sleep(for: lifetime)
            guard !Task.isCancelled else { return }
            self?.state.withLock { $0.waiting.removeValue(forKey: id) }?.behind.close()
        }
        let isPaired = state.withLock { state in
            guard state.paired.contains(device) else { return false }
            state.waiting[id] = Waiting(device: device, machine: machine, behind: behind, expiry: expiry)
            return true
        }
        guard isPaired else {
            expiry.cancel()
            behind.close()
            // The connection it came on is closed already.
            throw CancellationError()
        }
        return Ticket(path: Self.prefix + id, subprotocol: behind.subprotocol, expiresAt: expiresAt)
    }

    // A device that was removed keeps nothing behind a ticket, nor does one whose request was under way.
    func update(paired: Set<RemoteDeviceID>) {
        state.withLock { $0.paired = paired }
        drop { !paired.contains($0.device) }
    }

    private func drop(_ isGone: (Waiting) -> Bool) {
        let gone = state.withLock { state in
            let gone = state.waiting.filter { isGone($0.value) }
            for id in gone.keys { state.waiting[id] = nil }
            return gone.values
        }
        for ticket in gone {
            ticket.expiry.cancel()
            ticket.behind.close()
        }
    }

    // Once, only for the device that got it, and only by the protocol it is for.
    func take(_ path: String, by device: RemoteDeviceID, offering subprotocols: [String]) -> SocketBehind? {
        guard path.hasPrefix(Self.prefix) else { return nil }
        let id = String(path.dropFirst(Self.prefix.count))
        let taken = state.withLock { state -> Waiting? in
            guard let waiting = state.waiting[id], waiting.device == device,
                subprotocols.contains(waiting.behind.subprotocol)
            else { return nil }
            return state.waiting.removeValue(forKey: id)
        }
        taken?.expiry.cancel()
        return taken?.behind
    }

    func holds(_ id: String, for device: RemoteDeviceID?) -> Bool {
        state.withLock { state in state.waiting[id].map { $0.device == device } ?? false }
    }

    func follow(_ socket: any RemoteSocket) {
        state.withLock { state in
            state.open.removeAll { $0.socket == nil }
            state.open.append(Open(socket: socket))
        }
    }

    // This Mac stops serving: every client is told, and no ticket is good any more.
    func close() async {
        update(paired: [])
        let open = state.withLock { $0.open.compactMap(\.socket) }
        for socket in open { socket.end(.goingAway) }
        for socket in open { await socket.hasClosed() }
    }
}
