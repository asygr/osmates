import Darwin
import Foundation
import Metal
import Security
import os

// virglrenderer's render server, which runs each Venus context's Vulkan driver, and each Direct3D context's, in a
// process outside the worker, under App Sandbox (ADR-0254).
public struct RenderServer: Equatable, Sendable {
    // Its bundle's main program, whose sandbox the contexts' processes inherit.
    public var executable: URL
    // What the server starts for each context: the same program, signed to inherit a sandbox.
    public var contextExecutable: URL
    // The Khronos loader's manifest of the one driver it may load.
    public var driverManifest: URL
    // DXMT, which a Direct3D context's process loads by its name from the server's rpath; nil runs no Direct3D.
    public var direct3D: URL?

    public init(executable: URL, contextExecutable: URL, driverManifest: URL, direct3D: URL? = nil) {
        self.executable = executable
        self.contextExecutable = contextExecutable
        self.driverManifest = driverManifest
        self.direct3D = direct3D
    }

    // The name a Direct3D context's process opens DXMT by.
    public static let direct3DLibrary = "libdxmt-native.dylib"

    // The bundle scripts/build/embed-render-server.sh makes in the worker's Helpers. The server's rpath names its
    // Frameworks, with the loader, the driver and DXMT; one without DXMT runs no Direct3D.
    public static func inBundle(_ bundle: URL) -> RenderServer {
        let contents = bundle.appending(path: "Contents/Helpers/RenderServer.app/Contents")
        let direct3D = contents.appending(path: "Frameworks/\(direct3DLibrary)")
        return RenderServer(
            executable: contents.appending(path: "MacOS/virgl_render_server"),
            contextExecutable: contents.appending(path: "MacOS/virgl_render_context"),
            driverManifest: contents.appending(path: "Resources/kosmickrisp_icd.json"),
            direct3D: FileManager.default.fileExists(atPath: direct3D.path) ? direct3D : nil)
    }

    // Nothing of the worker's: the one driver, no layers, and the program of the contexts' processes. The loader and
    // DXMT look for their settings in the bundle, as a context can write where they would look in the container, which
    // every machine's contexts read; and DXMT keeps no log file there.
    var environment: [String: String] {
        let bundle = driverManifest.deletingLastPathComponent()
        return [
            "VK_DRIVER_FILES": driverManifest.path, "VK_LOADER_LAYERS_DISABLE": "~all~",
            "XDG_CONFIG_HOME": bundle.path, "XDG_DATA_HOME": bundle.path,
            "DXMT_CONFIG_FILE": bundle.appending(path: "dxmt.conf").path, "DXMT_LOG_PATH": "none",
            "RENDER_SERVER_EXEC_PATH": contextExecutable.path,
        ]
    }

    // Why Venus and Direct3D cannot run on this Mac from these files, or nil when they can.
    public func unavailability(device: (any MTLDevice)? = MTLCreateSystemDefaultDevice()) -> String? {
        for program in [executable, contextExecutable]
        where !FileManager.default.isExecutableFile(atPath: program.path) {
            return "the render server is missing"
        }
        guard FileManager.default.fileExists(atPath: driverManifest.path) else { return "the Vulkan driver is missing" }
        // macOS confines each program by its own signature, and starts one without the entitlement unconfined.
        guard Self.claims(executable, ["com.apple.security.app-sandbox"]),
            Self.claims(contextExecutable, ["com.apple.security.app-sandbox", "com.apple.security.inherit"])
        else { return "the render server is not signed for App Sandbox" }
        // KosmicKrisp draws with Metal 4.
        guard let device, device.supportsFamily(.metal4) else { return "the Mac's GPU has no Metal 4" }
        return nil
    }

    private static func claims(_ program: URL, _ entitlements: [String]) -> Bool {
        var code: SecStaticCode?
        var information: CFDictionary?
        guard SecStaticCodeCreateWithPath(program as CFURL, [], &code) == errSecSuccess, let code,
            SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &information)
                == errSecSuccess,
            let claimed = (information as? [CFString: Any])?[kSecCodeInfoEntitlementsDict] as? [String: Any]
        else { return false }
        return entitlements.allSatisfy { claimed[$0] as? Bool == true }
    }
}

public enum RenderServerError: Error, CustomStringConvertible {
    case socket(Int32)
    case spawn(Int32)

    public var description: String {
        switch self {
        case .socket(let code): "no socket for the render server: \(String(cString: strerror(code)))"
        case .spawn(let code): "the render server did not start: \(String(cString: strerror(code)))"
        }
    }
}

// The render server and its contexts' processes in a process group of their own, which `stop` ends.
public final class RenderServerProcess: @unchecked Sendable {
    private enum Phase {
        case running
        case ended(Int32)
        // The worker ends it: the end of its sockets or `stop` is no end of its own.
        case stopping
        case stopped
    }

    public let pid: pid_t
    // `phase` guards itself; the exit source, or a reader that looks first, reaps the server when it ends on its own.
    private let phase = OSAllocatedUnfairLock(initialState: Phase.running)
    private let exits: any DispatchSourceProcess
    // The contexts' processes and when each started.
    private let contexts = OSAllocatedUnfairLock(initialState: [pid_t: Int64]())
    private let memoryWatch: ContextMemoryWatch
    private static let logger = Logger(subsystem: "com.osmates.OSMates", category: "gpu")

    private init(pid: pid_t, contextMemory: UInt64) {
        self.pid = pid
        memoryWatch = ContextMemoryWatch(limit: contextMemory)
        exits = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: .global(qos: .utility))
    }

    deinit {
        stop()
    }

    // The worker's end of an AF_UNIX stream socket to the server, which virglrenderer's proxy takes. Its contexts
    // together hold `contextMemory` bytes at most.
    public static func launch(
        _ server: RenderServer, contextMemory: UInt64 = RenderServer.contextMemory(guest: 0)
    ) throws -> (process: RenderServerProcess, socket: Int32) {
        var pair: [Int32] = [-1, -1]
        guard socketpair(AF_UNIX, SOCK_STREAM, 0, &pair) == 0 else { throw RenderServerError.socket(errno) }
        for end in pair {
            _ = fcntl(end, F_SETFD, FD_CLOEXEC)
        }
        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        // The server logs to the system log; only its socket goes across.
        posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, "/dev/null", O_RDONLY, 0)
        posix_spawn_file_actions_addopen(&actions, STDOUT_FILENO, "/dev/null", O_WRONLY, 0)
        posix_spawn_file_actions_addopen(&actions, STDERR_FILENO, "/dev/null", O_WRONLY, 0)
        posix_spawn_file_actions_addinherit_np(&actions, pair[1])
        posix_spawn_file_actions_addchdir(&actions, "/")
        var attributes: posix_spawnattr_t?
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        posix_spawnattr_setflags(
            &attributes,
            Int16(POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK))
        posix_spawnattr_setpgroup(&attributes, 0)
        var everySignal = sigset_t()
        sigfillset(&everySignal)
        posix_spawnattr_setsigdefault(&attributes, &everySignal)
        var noSignal = sigset_t()
        sigemptyset(&noSignal)
        posix_spawnattr_setsigmask(&attributes, &noSignal)
        let arguments = [server.executable.path, "--socket-fd", String(pair[1])]
        let environment = server.environment.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }
        var pid: pid_t = 0
        let result = withCStrings(arguments) { argv in
            withCStrings(environment) { envp in
                posix_spawn(&pid, server.executable.path, &actions, &attributes, argv, envp)
            }
        }
        close(pair[1])
        guard result == 0 else {
            close(pair[0])
            throw RenderServerError.spawn(result)
        }
        let process = RenderServerProcess(pid: pid, contextMemory: contextMemory)
        process.watch()
        logger.notice("The render server runs as process \(pid, privacy: .public)")
        return (process, pair[0])
    }

    // A server that ended before the source was there is seen at once.
    private func watch() {
        exits.setEventHandler { [weak self] in self?.reapIfEnded() }
        exits.activate()
        reapIfEnded()
    }

    private func reapIfEnded() {
        let status: Int32? = phase.withLock { phase in
            guard case .running = phase else { return nil }
            var status: Int32 = 0
            guard waitpid(pid, &status, WNOHANG) == pid else { return nil }
            phase = .ended(status)
            return status
        }
        guard let status else { return }
        exits.cancel()
        Self.logger.error(
            "The render server ended by itself, \(Self.describe(status), privacy: .public); Venus stops until a restart"
        )
    }

    // Readers look at the process themselves: the exit source's utility queue may not have run yet on a busy Mac.
    public var hasEnded: Bool {
        reapIfEnded()
        return phase.withLock { phase in
            if case .running = phase { return false }
            return true
        }
    }

    // Its status when it ended before anyone stopped it, which the log names.
    public var endedByItself: Int32? {
        reapIfEnded()
        return phase.withLock { phase in
            if case .ended(let status) = phase { return status }
            return nil
        }
    }

    // Before the renderer closes its sockets: the server's exit after that is the stop's, and `stop` reaps it.
    public func willStop() {
        reapIfEnded()
        phase.withLock { phase in
            if case .running = phase { phase = .stopping }
        }
        exits.cancel()
    }

    // After each context's creation, before its process reads a command: one a guest takes over could leave the group and
    // end the server, and `stop` still ends it. False once the server ended, when its group's number may be another's.
    func holdContexts() -> Bool {
        let group = Self.processes(KERN_PROC_PGRP, pid)
        guard !hasEnded else { return false }
        contexts.withLock { held in
            held = held.filter(Self.isRunning)
            held.merge(group.filter { $0.key != pid }) { $1 }
        }
        memoryWatch.start { [weak self] in self?.runningContexts() ?? [:] }
        return true
    }

    var contextProcesses: [pid_t] {
        contexts.withLock { Array($0.keys) }
    }

    private func runningContexts() -> [pid_t: Int64] {
        contexts.withLock { held in
            held = held.filter(Self.isRunning)
            return held
        }
    }

    static func isRunning(_ process: pid_t, started: Int64) -> Bool {
        processes(KERN_PROC_PID, process)[process] == started
    }

    // When each process started, in microseconds, which tells one from a later one of its number.
    private static func processes(_ filter: Int32, _ value: pid_t) -> [pid_t: Int64] {
        var name = [CTL_KERN, KERN_PROC, filter, value]
        var size = 0
        guard sysctl(&name, 4, nil, &size, nil, 0) == 0, size > 0 else { return [:] }
        let stride = MemoryLayout<kinfo_proc>.stride
        var found = [kinfo_proc](repeating: kinfo_proc(), count: size / stride)
        guard sysctl(&name, 4, &found, &size, nil, 0) == 0 else { return [:] }
        return Dictionary(
            found.prefix(size / stride).filter { $0.kp_proc.p_stat != CChar(SZOMB) }.map { process in
                let start = process.kp_proc.p_starttime
                return (process.kp_proc.p_pid, Int64(start.tv_sec) * 1_000_000 + Int64(start.tv_usec))
            }, uniquingKeysWith: { first, _ in first })
    }

    // One that ended by itself was reaped, and its group's number may be another's.
    public func stop() {
        let wasLive = phase.withLock { phase in
            let live =
                switch phase {
                case .running, .stopping: true
                case .ended, .stopped: false
                }
            phase = .stopped
            return live
        }
        exits.cancel()
        if wasLive {
            killpg(pid, SIGKILL)
            var status: Int32 = 0
            while waitpid(pid, &status, 0) < 0, errno == EINTR {}
        }
        let held = contexts.withLock { contexts in
            defer { contexts = [:] }
            return contexts
        }
        for (context, start) in held where Self.isRunning(context, started: start) {
            kill(context, SIGKILL)
        }
    }

    static func describe(_ status: Int32) -> String {
        let signal = status & 0x7F
        return signal == 0 ? "status \((status >> 8) & 0xFF)" : "signal \(signal)"
    }
}

// The strings as a NULL-terminated array of C strings for the length of `body`.
private func withCStrings<T>(_ strings: [String], _ body: ([UnsafeMutablePointer<CChar>?]) -> T) -> T {
    let pointers = strings.map { strdup($0) } + [nil]
    defer {
        for pointer in pointers {
            free(pointer)
        }
    }
    return body(pointers)
}
