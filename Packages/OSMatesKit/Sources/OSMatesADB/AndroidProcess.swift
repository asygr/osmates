import Foundation
import OSMatesApplication
import OSMatesDomain

// A program over the shell service. Android ends it with the stream, so it doesn't outlive the connection.
final class AndroidProcess: Sendable {
    // Both of the program's streams come over one of adb's: it waits once either holds this much unread.
    static let maximumKept = 1 << 20
    static let killGrace = Duration.seconds(5)
    // sh takes the script as one argument, which Linux holds to 128 KiB (MAX_ARG_STRLEN).
    static let maximumScript = 128 * 1024 - 1

    private struct State: Sendable {
        enum Phase: Sendable {
            case starting
            case running
            case ended(GuestProcessState)
            case failed(ServiceError)
        }

        var phase = Phase.starting
        var pid: UInt32?
        var output = ByteWindow()
        var error = ByteWindow()
        var input = ByteWindow()
        var inputEnds: Bool
        var signals: Set<Int32> = []
        var timedOut = false
        var lastAsked = SuspendingClock.now

        var isRunning: Bool {
            switch phase {
            case .starting, .running: true
            case .ended, .failed: false
            }
        }

        mutating func end(_ code: UInt8) {
            guard isRunning else { return }
            // The shell protocol gives 128 and the number for a signal, as a program can exit with too: only one the
            // host sent is told apart.
            let signal = Int32(code) - 128
            let killed = signals.contains(signal)
            phase = .ended(
                GuestProcessState(
                    isRunning: false, exitCode: killed ? nil : Int32(code), signal: killed ? signal : nil,
                    timedOut: timedOut))
        }
    }

    private let state: Watched<State>
    private let id: String
    private let guest: AndroidShell
    private let work = Watched<Task<Void, Never>?>(nil)

    init(_ request: GuestProcessRequest, id: String, on guest: AndroidShell) throws {
        let script = try Self.script(for: request)
        self.id = id
        self.guest = guest
        state = Watched(State(inputEnds: !request.takesInput))
        let task = Task { [state, guest] in
            await Self.run(script, state, on: guest, timeout: request.timeout)
        }
        work.update { $0 = task }
    }

    static func script(for request: GuestProcessRequest) throws -> String {
        try request.validate()
        guard request.user == nil || request.user == "shell" else {
            throw ServiceError.guestFeatureUnavailable("Android runs programs as its shell user alone")
        }
        guard !request.runsOnDesktop else {
            throw ServiceError.guestFeatureUnavailable("Android has no desktop session to run programs in")
        }
        guard request.architecture != .x64 else {
            throw ServiceError.guestFeatureUnavailable("Android runs arm64 programs alone")
        }
        let words = request.arguments.map(ADBShellReader.quoted)
        var lines: [String] = []
        if let folder = request.workingDirectory {
            lines.append("cd \(ADBShellReader.quoted(folder)) || exit 1")
        }
        let missing = ADBShellReader.quoted("\(request.arguments[0]): not found")
        lines.append("command -v \(words[0]) >/dev/null || { echo \(missing) >&2; exit 127; }")
        lines.append("echo $$")
        let variables = request.environment.sorted { $0.key < $1.key }
            .map { ADBShellReader.quoted("\($0.key)=\($0.value)") }
        let command = (variables.isEmpty ? [] : ["env"] + variables) + words
        lines.append("exec \(command.joined(separator: " "))\(request.takesInput ? "" : " </dev/null")")
        let script = lines.joined(separator: "\n")
        guard script.utf8.count <= maximumScript else {
            throw ServiceError.invalidGuestRequest("An Android command takes at most \(maximumScript) bytes.")
        }
        return script
    }

    // MARK: - Running

    private static func run(
        _ script: String, _ state: Watched<State>, on guest: AndroidShell, timeout: Duration?
    ) async {
        do {
            let stream = try await guest.open(script)
            try await withThrowingTaskGroup(of: Bool.self) { group in
                group.addTask {
                    try await readAll(of: stream, into: state, on: guest)
                    return true
                }
                group.addTask {
                    try await writeInput(to: stream, from: state)
                    return false
                }
                if let timeout {
                    group.addTask {
                        try await guest.deadline.waitOut(timeout)
                        state.update { $0.timedOut = true }
                        try? await kill(state, with: "KILL", 9, on: guest)
                        try await guest.deadline.waitOut(killGrace)
                        state.update { $0.end(128 + 9) }
                        return true
                    }
                }
                defer { group.cancelAll() }
                while let hasEnded = try await group.next(), !hasEnded {}
            }
        } catch {
            state.update { state in
                guard state.isRunning else { return }
                state.phase = .failed(
                    (error as? ServiceError)
                        ?? .guestRequestFailed("Android ended the program without saying how it went."))
            }
        }
    }

    // Until the exit packet. The first line of output is the process id, ahead of anything the program writes.
    private static func readAll(of stream: ADBStream, into state: Watched<State>, on guest: AndroidShell) async throws {
        var reader = ADBShellReader()
        var head = Data()
        while let data = try await stream.read(upTo: ADBPacketReader.maximumPayload) {
            let events: [ADBShellReader.Event]
            do {
                events = try reader.read(data)
            } catch {
                throw guest.connection.violation(error.words)
            }
            for event in events {
                switch event {
                case .output(var bytes):
                    if state.read({ $0.pid == nil }) {
                        head.append(bytes)
                        let started: UInt32?
                        do {
                            started = try startedProcess(&head)
                        } catch {
                            throw guest.connection.violation(error.words)
                        }
                        guard let pid = started else { continue }
                        bytes = head
                        state.update { state in
                            state.pid = pid
                            state.phase = .running
                        }
                    }
                    let kept = bytes
                    state.update { $0.output.append(kept) }
                case .error(let bytes):
                    state.update { $0.error.append(bytes) }
                case .exit(let code):
                    try state.update { state -> Result<Void, ServiceError> in
                        guard state.pid != nil else {
                            return .failure(
                                .guestRequestFailed(AndroidShell.words(state.error.bytes, status: code)))
                        }
                        state.end(code)
                        return .success(())
                    }.get()
                    return
                }
            }
            try await state.wait { state -> Void? in
                max(state.output.count, state.error.count) < maximumKept ? () : nil
            }
        }
        throw ADBStreamError.closed
    }

    // Takes the line of the process id off `head`; nil while it isn't whole.
    static func startedProcess(_ head: inout Data) throws(ADBProtocolError) -> UInt32? {
        guard let end = head.firstIndex(of: 0x0A) else {
            guard head.count <= 10 else { throw ADBProtocolError("no process id for a program") }
            return nil
        }
        guard let pid = UInt32(String(decoding: head[..<end], as: UTF8.self)), pid > 1, pid <= Int32.max else {
            throw ADBProtocolError("a process id that isn't one")
        }
        head = Data(head[head.index(after: end)...])
        return pid
    }

    private static func writeInput(to stream: ADBStream, from state: Watched<State>) async throws {
        do {
            while true {
                let data = try await state.wait { state -> Data? in
                    guard state.input.count > 0 || state.inputEnds else { return nil }
                    return state.input.takeFirst(stream.largestWrite - 5)
                }
                guard !data.isEmpty else { break }
                try await stream.write(ADBShellReader.input(data))
            }
            try await stream.write(ADBShellReader.closeInput)
        } catch ADBStreamError.closed {
            // The program ended, which the output's side reports.
        }
    }

    // The program leads a session of its own under adbd, so its group is all it started.
    private static func kill(_ state: Watched<State>, with name: String, _ number: Int32, on guest: AndroidShell)
        async throws
    {
        let pid = state.update { state -> UInt32? in
            guard state.isRunning, let pid = state.pid else { return nil }
            state.signals.insert(number)
            return pid
        }
        guard let pid else { return }
        let result = try await guest.run("kill -s \(name) -- -\(pid)")
        if result.status != 0, state.read(\.isRunning) {
            throw ServiceError.guestRequestFailed(result.words)
        }
    }

    // MARK: - Requests

    var isRunning: Bool { state.read(\.isRunning) }
    var lastAsked: SuspendingClock.Instant { state.read(\.lastAsked) }

    func started() async throws -> GuestProcessStart {
        let pid = try await state.wait { state -> UInt32? in
            if let pid = state.pid { return pid }
            if case .failed(let error) = state.phase { throw error }
            return nil
        }
        return GuestProcessStart(process: id, pid: pid)
    }

    func write(_ data: Data, at offset: UInt64, closing: Bool, waiting wait: Duration) async throws -> UInt64 {
        let (end, overflow) = offset.addingReportingOverflow(UInt64(data.count))
        guard !overflow else { throw GuestRequestError.invalidOffset(offset) }
        let taken = try await state.wait(upTo: wait, on: guest.deadline.clock) { state -> UInt64? in
            state.lastAsked = .now
            let before = state.input.end
            if before < end {
                guard state.isRunning, !state.inputEnds else { throw ServiceError.guestInputClosed }
                guard state.input.accept(data, at: offset, room: Self.maximumKept) else {
                    throw GuestRequestError.invalidOffset(offset)
                }
            }
            if state.input.end >= end {
                state.inputEnds = state.inputEnds || closing
                return end
            }
            return state.input.end > before ? state.input.end : nil
        }
        return taken ?? state.read { max(offset, min($0.input.end, end)) }
    }

    func read(_ stream: GuestOutputStream, at offset: UInt64, length: Int, waiting wait: Duration) async throws
        -> GuestOutputChunk
    {
        let part: WritableKeyPath<State, ByteWindow> & Sendable =
            stream == .standardOutput ? \.output : \.error
        let chunk = try await state.wait(upTo: wait, on: guest.deadline.clock) { state -> GuestOutputChunk? in
            state.lastAsked = .now
            guard offset >= state[keyPath: part].start else {
                throw ServiceError.guestOutputDiscarded(available: state[keyPath: part].start)
            }
            guard state[keyPath: part].drop(before: offset) else { throw GuestRequestError.invalidOffset(offset) }
            let kept = state[keyPath: part]
            if case .failed(let error) = state.phase, kept.count == 0 { throw error }
            guard kept.count > 0 || !state.isRunning else { return nil }
            return GuestOutputChunk(
                data: Data(kept.bytes.prefix(length)), offset: offset, isEnd: !state.isRunning && kept.count <= length)
        }
        return chunk ?? GuestOutputChunk(data: Data(), offset: offset, isEnd: false)
    }

    func wait(upTo wait: Duration) async throws -> GuestProcessState {
        try await state.wait(upTo: wait, on: guest.deadline.clock) { state -> GuestProcessState? in
            state.lastAsked = .now
            switch state.phase {
            case .starting, .running: return nil
            case .ended(let ended): return ended
            case .failed(let error): throw error
            }
        } ?? GuestProcessState(isRunning: true)
    }

    func signal(_ signal: GuestSignal) async throws {
        switch signal {
        case .interrupt: try await Self.kill(state, with: "INT", 2, on: guest)
        case .terminate: try await Self.kill(state, with: "TERM", 15, on: guest)
        case .kill: try await Self.kill(state, with: "KILL", 9, on: guest)
        }
    }

    // Ending the stream sends the program SIGHUP alone, which it may ignore.
    func release() async {
        try? await Self.kill(state, with: "KILL", 9, on: guest)
        work.read(\.self)?.cancel()
    }
}
