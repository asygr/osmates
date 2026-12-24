import Foundation
import OSMatesRemoteAPI
import OSMatesRemoteProtocol
import OSMatesScreenViewer
import OSMatesScreenWire
import Synchronization

// The Mac's end of one terminal: the bytes of an SSH connection, which whoever stands for the machine reads and writes.
public final class FakeTerminal: Sendable {
    public let machineID: String
    // What the device sent. It ends with the terminal.
    public let received: AsyncStream<Data>
    private let arrived: AsyncStream<Data>.Continuation
    public let outgoing: AsyncThrowingStream<Data, any Error>
    private let out: AsyncThrowingStream<Data, any Error>.Continuation
    private let isEnded = Mutex(false)

    init(machineID: String) {
        self.machineID = machineID
        (received, arrived) = AsyncStream.makeStream()
        (outgoing, out) = AsyncThrowingStream.makeStream()
    }

    public var isClosed: Bool { isEnded.withLock { $0 } }

    public func send(_ data: Data) { out.yield(data) }
    public func take(_ data: Data) { arrived.yield(data) }

    // Nil breaks the connection.
    public func end(_ code: ScreenClose?) {
        let isFirst = isEnded.withLock { isEnded in
            defer { isEnded = true }
            return !isEnded
        }
        guard isFirst else { return }
        arrived.finish()
        out.finish(throwing: ChannelEnd(code))
    }

    // The device's end, in this process.
    public var channel: any ScreenChannel { Channel(terminal: self) }

    private struct Channel: ScreenChannel {
        let terminal: FakeTerminal

        func receive() async throws(ChannelEnd) -> Data {
            do {
                // The stream keeps its place: each read takes the next one.
                var iterator = terminal.outgoing.makeAsyncIterator()
                if let data = try await iterator.next() { return data }
            } catch {
                throw error as? ChannelEnd ?? ChannelEnd()
            }
            throw ChannelEnd()
        }

        func send(_ message: Data) { terminal.take(message) }
        func ping() async -> Bool { !terminal.isClosed }
        func close(_ code: ScreenClose) { terminal.end(code) }
    }
}

// What stands for the machines' SSH servers.
public struct FakeShell: Sendable {
    public var userName: String
    public var hostName: String?
    // As in known_hosts, without the name.
    public var hostKeys: [String]
    // Runs for as long as the terminal does. `key` is the device's, as in authorized_keys.
    public var serve: @Sendable (FakeTerminal, _ key: String) async -> Void

    public init(
        userName: String, hostName: String? = nil, hostKeys: [String],
        serve: @escaping @Sendable (FakeTerminal, _ key: String) async -> Void
    ) {
        self.userName = userName
        self.hostName = hostName
        self.hostKeys = hostKeys
        self.serve = serve
    }
}

// The tickets for terminals, and those that are open.
public final class FakeTerminals: Sendable {
    private struct Ticket {
        var machineID: String
        var key: String
        var caller: String?
        var end: Date
    }

    private struct State {
        var shell: FakeShell?
        var shells: [String: FakeShell] = [:]
        var tickets: [String: Ticket] = [:]
        var open: [FakeTerminal] = []
        var ticketCount = 0
        // New host keys the person hasn't accepted, by machine.
        var changed: [String: [String]] = [:]
    }

    private let now: @Sendable () -> Date
    private let state = Mutex(State())

    init(now: @escaping @Sendable () -> Date) { self.now = now }

    // Of every machine without one of its own.
    public func set(_ shell: FakeShell) { state.withLock { $0.shell = shell } }
    // Nil has SSH off.
    public func set(_ shell: FakeShell?, for machineID: String) { state.withLock { $0.shells[machineID] = shell } }

    // The machine has these from here on, as after it was installed again.
    public func changeHostKeys(of machineID: String, to fingerprints: [String]) {
        state.withLock { $0.changed[machineID] = fingerprints }
    }

    func accept(_ fingerprints: [String], of machineID: String) -> Bool {
        state.withLock { state in
            guard Set(state.changed[machineID] ?? []) == Set(fingerprints) else { return false }
            state.changed[machineID] = nil
            return true
        }
    }

    func ticket(for machineID: String, key: String) throws -> Components.Schemas.Terminal {
        let end = now() + 30
        return try state.withLock { state in
            guard let shell = state.shells[machineID] ?? state.shell else {
                throw ProblemError(409, .sshOff, "Turn on SSH for this machine at the Mac.")
            }
            if let changed = state.changed[machineID] {
                var problem = ProblemError(409, .hostKeyChanged, "This machine has other SSH keys than before.")
                problem.fingerprints = changed
                throw problem
            }
            state.open.removeAll(where: \.isClosed)
            guard state.open.count < 4 else {
                throw ProblemError(409, .tooManyTerminals, "This device has 4 terminals open.")
            }
            state.ticketCount += 1
            let id = "terminal\(state.ticketCount)"
            state.tickets[id] = Ticket(machineID: machineID, key: key, caller: Caller.current?.id, end: end)
            return .init(
                socket: .init(path: "/v1/sockets/\(id)", _protocol: TerminalWire.subprotocol, expiresAt: end),
                userName: shell.userName, hostName: shell.hostName, hostKeys: shell.hostKeys)
        }
    }

    // Nil for a ticket that was used, is over, is somebody else's or is for a screen.
    public func open(_ path: String, by caller: String?) -> FakeTerminal? {
        let opened = state.withLock { state -> (FakeTerminal, FakeShell, String)? in
            guard let ticket = state.tickets.removeValue(forKey: String(path.split(separator: "/").last ?? "")),
                ticket.caller == caller, ticket.end > now(),
                let shell = state.shells[ticket.machineID] ?? state.shell
            else { return nil }
            let terminal = FakeTerminal(machineID: ticket.machineID)
            state.open.append(terminal)
            return (terminal, shell, ticket.key)
        }
        guard let (terminal, shell, key) = opened else { return nil }
        Task {
            await shell.serve(terminal, key)
            terminal.end(.done)
        }
        return terminal
    }

    // The newest terminal of a machine.
    public func terminal(of machineID: String) -> FakeTerminal? {
        state.withLock { $0.open.last { $0.machineID == machineID && !$0.isClosed } }
    }

    func follow(_ machine: Components.Schemas.Machine) {
        guard !FakeScreens.isOn(machine) else { return }
        let open = state.withLock { $0.open.filter { $0.machineID == machine.summary.id } }
        for terminal in open { terminal.end(.machineStopped) }
    }
}

extension FakeAPI {
    public func openTerminal(_ input: Operations.OpenTerminal.Input) async throws -> Operations.OpenTerminal.Output {
        guard case .json(let body) = input.body, body.publicKey.hasPrefix("ecdsa-sha2-nistp256 ") else {
            throw ProblemError(400, .invalidRequest, "No key.")
        }
        try reach(input.path.machineId)
        try await go(on: 0)
        return .created(
            .init(body: .json(try terminals.ticket(for: input.path.machineId, key: body.publicKey))))
    }

    public func acceptHostKeys(
        _ input: Operations.AcceptHostKeys.Input
    ) async throws -> Operations.AcceptHostKeys.Output {
        guard case .json(let body) = input.body else { throw ProblemError(400, .invalidRequest, "No keys.") }
        try reach(input.path.machineId)
        guard terminals.accept(body.fingerprints, of: input.path.machineId) else {
            throw ProblemError(409, .changedSinceShown, "The machine’s SSH keys changed again.")
        }
        return .noContent
    }
}
