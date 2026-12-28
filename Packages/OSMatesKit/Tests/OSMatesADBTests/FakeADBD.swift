import Darwin
import Foundation
import Synchronization

@testable import OSMatesADB

// adbd's end of a socket pair: every stream has a thread of its own, off the pool the connection's own work needs.
final class FakeADBD: Sendable {
    typealias Service = @Sendable (Stream) -> Void

    // What a test makes of a service; nil refuses it.
    let services: @Sendable (String) -> Service?
    let delaysAcks: Bool
    let maximumPayload: Int
    let packets = Mutex<[ADBPacket]>([])
    private let socket: Int32
    private let features: String
    private let sending = NSLock()
    private let streams = Mutex<[UInt32: Stream]>([:])

    private init(
        _ socket: Int32, delaysAcks: Bool, maximumPayload: Int, features: String,
        services: @escaping @Sendable (String) -> Service?
    ) {
        self.socket = socket
        self.delaysAcks = delaysAcks
        self.maximumPayload = maximumPayload
        self.features = features
        self.services = services
    }

    // Closed only once no stream's thread can write to it: another test's connection may get the same number.
    deinit { Darwin.close(socket) }

    static func pair() -> (FileHandle, Int32) {
        var sockets: [Int32] = [0, 0]
        _ = socketpair(AF_UNIX, SOCK_STREAM, 0, &sockets)
        var on: Int32 = 1
        setsockopt(sockets[1], SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        for socket in sockets { _ = fcntl(socket, F_SETFD, FD_CLOEXEC) }
        return (FileHandle(fileDescriptor: sockets[0], closeOnDealloc: false), sockets[1])
    }

    static func start(
        delaysAcks: Bool = true, maximumPayload: Int = 1 << 20, features: String = "shell_v2,cmd,stat_v2",
        services: @escaping @Sendable (String) -> Service?
    ) -> (FileHandle, FakeADBD) {
        let (handle, socket) = pair()
        let daemon = FakeADBD(
            socket, delaysAcks: delaysAcks, maximumPayload: maximumPayload, features: features, services: services)
        Thread { daemon.serve() }.start()
        return (handle, daemon)
    }

    private func serve() {
        while let packet = receive() {
            packets.withLock { $0.append(packet) }
            switch packet.command {
            case .connect:
                let offered = features + (delaysAcks ? ",delayed_ack" : "")
                send(
                    .connect, 0x0100_0001, UInt32(maximumPayload),
                    Data("device::ro.product.name=fake;ro.product.model=Fake;features=\(offered);".utf8))
            case .open:
                let name = String(decoding: packet.payload.dropLast(), as: UTF8.self)
                guard let service = services(name) else {
                    send(.close, 0, packet.first)
                    continue
                }
                let stream = Stream(
                    id: 1000 + packet.first, peer: packet.first, window: delaysAcks ? Int(packet.second) : nil, on: self
                )
                streams.withLock { $0[packet.first] = stream }
                acknowledge(stream, 32 << 20)
                Thread {
                    service(stream)
                    stream.close()
                }.start()
            case .okay:
                let bytes = packet.payload.count == 4 ? Int(packet.payload.littleEndian(UInt32.self, at: 0)) : nil
                streams.withLock { $0[packet.first] }?.acknowledged(bytes)
            case .write:
                streams.withLock { $0[packet.first] }?.received(packet.payload)
            case .close:
                streams.withLock { $0.removeValue(forKey: packet.first) }?.ended()
            case .authenticate, .startTLS:
                break
            }
        }
        let left = streams.withLock { streams in
            defer { streams = [:] }
            return Array(streams.values)
        }
        for stream in left { stream.ended() }
        hangUp()
    }

    func hangUp() {
        shutdown(socket, SHUT_RDWR)
    }

    fileprivate func acknowledge(_ stream: Stream, _ bytes: Int) {
        var payload = Data()
        if delaysAcks { payload.append(littleEndian: UInt32(bytes)) }
        send(.okay, stream.id, stream.peer, payload)
    }

    func send(_ command: ADBPacket.Command, _ first: UInt32, _ second: UInt32, _ payload: Data = Data()) {
        send(ADBPacket(command: command, first: first, second: second, payload: payload).encoded)
    }

    func send(_ data: Data) {
        sending.withLock {
            Self.write(data, to: socket)
        }
    }

    @discardableResult
    static func write(_ data: Data, to descriptor: Int32) -> Bool {
        data.withUnsafeBytes { bytes in
            var done = 0
            while done < bytes.count {
                let count = Darwin.write(descriptor, bytes.baseAddress?.advanced(by: done), bytes.count - done)
                guard count > 0 else { return false }
                done += count
            }
            return true
        }
    }

    private func receive() -> ADBPacket? {
        guard let header = Self.read(24, from: socket),
            let command = ADBPacket.Command(rawValue: header.littleEndian(UInt32.self, at: 0)),
            let payload = Self.read(Int(header.littleEndian(UInt32.self, at: 12)), from: socket)
        else { return nil }
        return ADBPacket(
            command: command, first: header.littleEndian(UInt32.self, at: 4),
            second: header.littleEndian(UInt32.self, at: 8), payload: payload)
    }

    static func read(_ count: Int, from descriptor: Int32) -> Data? {
        var data = Data(count: count)
        var done = 0
        while done < count {
            let got = data.withUnsafeMutableBytes {
                Darwin.read(descriptor, $0.baseAddress?.advanced(by: done), count - done)
            }
            guard got > 0 else { return nil }
            done += got
        }
        return data
    }

    // The daemon's side of one stream, whose calls block.
    final class Stream: Sendable {
        private struct State {
            var received = Data()
            var credit: Int
            var hasEnded = false
        }

        let id: UInt32
        let peer: UInt32
        private let window: Int?
        private let daemon: FakeADBD
        // Guards the state.
        private let changed = NSCondition()
        nonisolated(unsafe) private var state: State

        fileprivate init(id: UInt32, peer: UInt32, window: Int?, on daemon: FakeADBD) {
            self.id = id
            self.peer = peer
            self.window = window
            self.daemon = daemon
            state = State(credit: window ?? 1)
        }

        private func change(_ body: (inout State) -> Void) {
            changed.withLock {
                body(&state)
                changed.broadcast()
            }
        }

        private func wait<Found>(for body: (inout State) -> Found?) -> Found {
            changed.lock()
            defer { changed.unlock() }
            while true {
                if let found = body(&state) { return found }
                changed.wait()
            }
        }

        fileprivate func acknowledged(_ bytes: Int?) {
            change { $0.credit = window == nil ? 1 : $0.credit + (bytes ?? 0) }
        }

        fileprivate func received(_ data: Data) { change { $0.received.append(data) } }

        fileprivate func ended() { change { $0.hasEnded = true } }

        var hasEnded: Bool { changed.withLock { state.hasEnded } }

        func waitForEnd() { wait { $0.hasEnded ? () : nil } }

        // What came; empty once the host closed the stream.
        func read(upTo limit: Int = .max) -> Data {
            let data = wait { state -> Data? in
                if state.received.isEmpty { return state.hasEnded ? Data() : nil }
                defer { state.received = Data(state.received.dropFirst(limit)) }
                return Data(state.received.prefix(limit))
            }
            if !data.isEmpty { daemon.acknowledge(self, data.count) }
            return data
        }

        func read(exactly count: Int) -> Data {
            var data = Data()
            while data.count < count {
                let more = read(upTo: count - data.count)
                if more.isEmpty { break }
                data.append(more)
            }
            return data
        }

        // As adbd, it sends a whole message while any credit is left.
        @discardableResult
        func write(_ data: Data) -> Bool {
            var rest = data[...]
            while !rest.isEmpty {
                let piece = Data(rest.prefix(min(256 << 10, daemon.maximumPayload)))
                let goes = wait { state -> Bool? in
                    if state.hasEnded { return false }
                    guard state.credit > 0 else { return nil }
                    state.credit -= window == nil ? 1 : piece.count
                    return true
                }
                guard goes else { return false }
                daemon.send(.write, id, peer, piece)
                rest = rest.dropFirst(piece.count)
            }
            return true
        }

        func close() {
            let isOpen = daemon.streams.withLock { $0.removeValue(forKey: peer) } != nil
            if isOpen { daemon.send(.close, id, peer) }
            ended()
        }

        // MARK: - The shell protocol

        func part(_ id: UInt8, _ data: Data) {
            var packet = Data([id])
            packet.append(littleEndian: UInt32(data.count))
            write(packet + data)
        }

        func answer(_ output: String = "", error: String = "", status: UInt8 = 0) {
            if !output.isEmpty { part(1, Data(output.utf8)) }
            if !error.isEmpty { part(2, Data(error.utf8)) }
            part(3, Data([status]))
        }

        // The parts of the input until it closes; nil then, or once the stream ended.
        func input() -> Data? {
            let header = read(exactly: 5)
            guard header.count == 5, header[0] == 0 else { return nil }
            return read(exactly: Int(header.littleEndian(UInt32.self, at: 1)))
        }
    }
}

// Runs a script with this Mac's sh as adbd does: in a session of its own, with pipes. toybox's options that Darwin's
// tools lack come from `tools`.
enum MacShell {
    static let tools: URL = {
        let folder = FileManager.default.temporaryDirectory.appending(path: "osmates-adb-tools-\(getpid())")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let scripts = [
            "getprop": """
            #!/bin/sh
            case $1 in
            ro.build.version.release) echo 17 ;;
            ro.build.fingerprint) echo generic/fake/fake:17/test/1:userdebug/test-keys ;;
            sys.boot_completed) echo 1 ;;
            *) echo ;;
            esac

            """,
            "setsid": "#!/usr/bin/perl\nuse POSIX;\nPOSIX::setsid();\nexec @ARGV;\n",
            "stat": "#!/bin/sh\nexec /usr/bin/stat -L -f %z \"$4\"\n",
            "dd": """
            #!/usr/bin/perl
            my %o = map { split(/=/, $_, 2) } @ARGV;
            if (defined $o{if}) {
                open(F, '<', $o{if}) or die "$o{if}: $!\\n";
                seek(F, $o{skip}, 0);
                defined read(F, my $d, $o{count}) or die "$o{if}: $!\\n";
                print $d;
            } else {
                open(F, '+<', $o{of}) or die "$o{of}: $!\\n";
                seek(F, $o{seek}, 0);
                local $/;
                print F <STDIN>;
            }

            """,
        ]
        for (name, script) in scripts {
            let file = folder.appending(path: name)
            try? script.write(to: file, atomically: true, encoding: .utf8)
            chmod(file.path, 0o755)
        }
        return folder
    }()

    // Stats a path of this Mac as adbd's sync service does, v2 or v1, until the host closes the stream.
    static func sync(_ stream: FakeADBD.Stream) {
        while true {
            let header = stream.read(exactly: 8)
            guard header.count == 8 else { return }
            let id = String(decoding: header.prefix(4), as: UTF8.self)
            let path = String(
                decoding: stream.read(exactly: Int(header.littleEndian(UInt32.self, at: 4))), as: UTF8.self)
            var status = Darwin.stat()
            let failed: Bool
            if id == "STA2" { failed = stat(path, &status) != 0 } else { failed = lstat(path, &status) != 0 }
            let error = failed ? UInt32(errno) : 0
            var reply = Data(header.prefix(4))
            if id == "STAT" {
                for word in [failed ? 0 : UInt32(status.st_mode), UInt32(status.st_size), 0] {
                    reply.append(littleEndian: word)
                }
            } else {
                reply.append(littleEndian: error)
                reply.append(Data(count: 16))
                reply.append(littleEndian: failed ? 0 : UInt32(status.st_mode))
                reply.append(Data(count: 12))
                reply.append(littleEndian: failed ? 0 : UInt64(status.st_size))
                reply.append(Data(count: 24))
            }
            stream.write(reply)
        }
    }

    static func service(_ name: String) -> FakeADBD.Service? {
        if name == "sync:" { return { sync($0) } }
        guard let script = name.split(separator: ":", maxSplits: 1).last.map(String.init),
            name.hasPrefix("shell,v2,raw:")
        else { return nil }
        return { stream in run(script, on: stream) }
    }

    private static func run(_ script: String, on stream: FakeADBD.Stream) {
        var pipes = [[Int32]](repeating: [0, 0], count: 3)
        for index in pipes.indices {
            pipe(&pipes[index])
            for end in pipes[index] { _ = fcntl(end, F_SETFD, FD_CLOEXEC) }
        }
        let theirs = [pipes[0][0], pipes[1][1], pipes[2][1]]
        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        for (number, end) in theirs.enumerated() { posix_spawn_file_actions_adddup2(&actions, end, Int32(number)) }
        var attributes: posix_spawnattr_t?
        posix_spawnattr_init(&attributes)
        // A dispatch thread holds signals back, which the program would inherit.
        var none = sigset_t()
        sigemptyset(&none)
        posix_spawnattr_setsigmask(&attributes, &none)
        posix_spawnattr_setflags(
            &attributes, Int16(POSIX_SPAWN_SETSID | POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSIGMASK))
        defer {
            posix_spawn_file_actions_destroy(&actions)
            posix_spawnattr_destroy(&attributes)
        }
        var arguments: [UnsafeMutablePointer<CChar>?] = [strdup("sh"), strdup("-c"), strdup(script), nil]
        var environment: [UnsafeMutablePointer<CChar>?] = [
            strdup("PATH=\(tools.path):/usr/bin:/bin:/usr/sbin:/sbin"), nil,
        ]
        defer { for text in arguments + environment { free(text) } }
        var pid: pid_t = 0
        guard posix_spawn(&pid, "/bin/sh", &actions, &attributes, &arguments, &environment) == 0 else { return }
        for end in theirs { close(end) }
        let input = pipes[0][1]
        _ = fcntl(input, F_SETNOSIGPIPE, 1)
        let done = DispatchGroup()
        for (id, end) in [(UInt8(1), pipes[1][0]), (UInt8(2), pipes[2][0])] {
            done.enter()
            Thread {
                var bytes = [UInt8](repeating: 0, count: 60_000)
                while case let count = Darwin.read(end, &bytes, bytes.count), count > 0 {
                    stream.part(id, Data(bytes.prefix(count)))
                }
                close(end)
                done.leave()
            }.start()
        }
        Thread {
            while let data = stream.input() { FakeADBD.write(data, to: input) }
            close(input)
            // The host closed the stream: adbd hangs the session up.
            stream.waitForEnd()
            if kill(pid, 0) == 0 { kill(-pid, SIGHUP) }
        }.start()
        done.wait()
        var status: Int32 = 0
        waitpid(pid, &status, 0)
        let signal = status & 0x7F
        stream.part(3, Data([signal == 0 ? UInt8(status >> 8 & 0xFF) : 0x80 | UInt8(signal)]))
    }
}
