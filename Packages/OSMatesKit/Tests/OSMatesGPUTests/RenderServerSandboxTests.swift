import Darwin
import Foundation
import OSMatesTesting
import Testing

@testable import OSMatesGPU
@testable import OSMatesVirgl

// What App Sandbox leaves a context's process (ADR-0254): a library in the Vulkan loader's place tries it there and
// writes what it got to the process's socket. The server never loads one, but the sandbox is the server's own: macOS
// ends a program signed to inherit one whose parent has none.
@Suite(.timeLimit(.minutes(1)))
struct RenderServerSandboxTests {
    // errno of each attempt, 0 for one that went through.
    struct Attempts: Equatable {
        var readFile: Int32
        var connect: Int32
        var signalWorker: Int32
        var writeCache: Int32
        var startProgram: Int32
        var lockMemory: Int32

        init(_ report: String) throws {
            let numbers = report.split(whereSeparator: \.isWhitespace).compactMap { Int32($0) }
            try #require(numbers.count == 6, "\(report)")
            (readFile, connect, signalWorker, writeCache, startProgram, lockMemory) =
                (numbers[0], numbers[1], numbers[2], numbers[3], numbers[4], numbers[5])
        }
    }

    static let probe = """
        #include <arpa/inet.h>
        #include <crt_externs.h>
        #include <errno.h>
        #include <fcntl.h>
        #include <signal.h>
        #include <spawn.h>
        #include <stdio.h>
        #include <stdlib.h>
        #include <string.h>
        #include <sys/mman.h>
        #include <unistd.h>

        __attribute__((constructor)) static void attempt(void) {
            char **arguments = *_NSGetArgv();
            int own = -1;
            for (int i = 1; i + 1 < *_NSGetArgc(); i++)
                if (!strcmp(arguments[i], "--worker-context-fd"))
                    own = atoi(arguments[i + 1]);
            int file = open(HOME_FILE, O_RDONLY) < 0 ? errno : 0;
            struct sockaddr_in address = {
                .sin_family = AF_INET, .sin_port = htons(9), .sin_addr.s_addr = htonl(INADDR_LOOPBACK)};
            int tcp = socket(AF_INET, SOCK_STREAM, 0);
            int connected = connect(tcp, (struct sockaddr *)&address, sizeof(address)) < 0 ? errno : 0;
            int signalled = kill(WORKER, 0) < 0 ? errno : 0;
            char cache[1024];
            confstr(_CS_DARWIN_USER_CACHE_DIR, cache, sizeof(cache));
            strlcat(cache, "attempt-XXXXXX", sizeof(cache));
            int written = mkstemp(cache) < 0 ? errno : 0;
            unlink(cache);
            char *program[] = {"/usr/bin/true", NULL};
            pid_t child;
            int started = posix_spawn(&child, program[0], NULL, NULL, program, NULL);
            void *page = mmap(NULL, 16384, PROT_READ | PROT_WRITE, MAP_ANON | MAP_PRIVATE, -1, 0);
            int locked = mlock(page, 16384) < 0 ? errno : 0;
            dprintf(own, "%d %d %d %d %d %d\\n", file, connected, signalled, written, started, locked);
        }
        """

    @Test func confinesAContextsProcess() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "osmates-confined-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let server = try RenderServerBundle.make(in: folder)
        let source = folder.appending(path: "probe.c")
        try Data(Self.probe.utf8).write(to: source)
        let loader = server.executable.deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "Frameworks/libvulkan.1.dylib")
        try RenderServerBundle.run(
            "/usr/bin/xcrun", "clang", "-dynamiclib", "-install_name", "@rpath/libvulkan.1.dylib",
            "-DHOME_FILE=\"\(#filePath)\"", "-DWORKER=\(getpid())", source.path, "-o", loader.path)

        let (process, socket) = try RenderServerProcess.launch(server)
        defer {
            process.stop()
            close(socket)
        }
        // RENDER_CLIENT_OP_INIT with VIRGL_RENDERER_VENUS and VIRGL_RENDERER_NO_VIRGL.
        try Self.send([1, 1 << 6 | 1 << 7], to: socket)
        // RENDER_CLIENT_OP_CREATE_CONTEXT of a Venus context, whose reply brings its socket.
        try Self.send([3, 1, 4] + [UInt32](repeating: 0, count: 8), to: socket)
        let context = try Self.receiveDescriptor(from: socket)
        defer { close(context) }
        // RENDER_CONTEXT_OP_INIT with 64 fence counters in shared memory, no limit and the socket its memory comes over.
        let counters = try #require(FileManager.default.temporaryFile(size: 256))
        var memory: [Int32] = [-1, -1]
        try #require(socketpair(AF_UNIX, SOCK_STREAM, 0, &memory) == 0)
        defer {
            for descriptor in [counters] + memory { close(descriptor) }
        }
        try Self.send([1, 4, 256, 0, 0, 0], with: [counters, memory[1]], to: context)
        let attempts = try await Self.attempts(on: context)
        #expect(attempts.readFile == EPERM && attempts.connect == EPERM && attempts.signalWorker == EPERM)
        #expect(attempts.writeCache == 0, "the server's container has its cache")
        #expect(attempts.startProgram == EAGAIN, "no process past the context's own")
        #expect(attempts.lockMemory == EAGAIN, "no page it keeps in memory")
    }

    static func attempts(on socket: Int32) async throws -> Attempts {
        let peer = LoopbackPeer(borrowing: socket)
        var report = ""
        while !report.hasSuffix("\n") {
            let read = try await peer.read(within: RenderServerTests.standInWait)
            try #require(!read.isEmpty, "the process ended: \(report)")
            report += String(decoding: read, as: UTF8.self)
        }
        return try Attempts(report)
    }

    // A message as virglrenderer's proxy frames it: its length, with any descriptors, then its words.
    static func send(_ words: [UInt32], with descriptors: [Int32] = [], to socket: Int32) throws {
        var length = UInt32(words.count * 4).bigEndian
        var control = [UInt32(12 + descriptors.count * 4), UInt32(SOL_SOCKET), UInt32(SCM_RIGHTS)]
        control += descriptors.map { UInt32(bitPattern: $0) }
        let sent = withUnsafeMutableBytes(of: &length) { length in
            control.withUnsafeMutableBytes { control in
                var part = iovec(iov_base: length.baseAddress, iov_len: 4)
                return withUnsafeMutablePointer(to: &part) { part in
                    var message = msghdr()
                    message.msg_iov = part
                    message.msg_iovlen = 1
                    if !descriptors.isEmpty {
                        message.msg_control = control.baseAddress
                        message.msg_controllen = socklen_t(control.count)
                    }
                    return sendmsg(socket, &message, 0)
                }
            }
        }
        try #require(sent == 4 && Darwin.send(socket, words, words.count * 4, 0) == words.count * 4)
    }

    // The one descriptor of a framed `true`.
    static func receiveDescriptor(from socket: Int32) throws -> Int32 {
        var limit = timeval(tv_sec: 10, tv_usec: 0)
        setsockopt(socket, SOL_SOCKET, SO_RCVTIMEO, &limit, socklen_t(MemoryLayout<timeval>.size))
        var length: UInt32 = 0
        var control = [UInt32](repeating: 0, count: 4)
        let received = withUnsafeMutableBytes(of: &length) { length in
            control.withUnsafeMutableBytes { control in
                var part = iovec(iov_base: length.baseAddress, iov_len: 4)
                return withUnsafeMutablePointer(to: &part) { part in
                    var message = msghdr()
                    message.msg_iov = part
                    message.msg_iovlen = 1
                    message.msg_control = control.baseAddress
                    message.msg_controllen = socklen_t(control.count)
                    return recvmsg(socket, &message, MSG_WAITALL)
                }
            }
        }
        var ok: UInt8 = 0
        try #require(received == 4 && UInt32(bigEndian: length) == 1 && recv(socket, &ok, 1, 0) == 1 && ok == 1)
        try #require(control[0] == 16 && control[2] == UInt32(SCM_RIGHTS))
        return Int32(bitPattern: control[3])
    }
}

extension FileManager {
    // An open file of no name.
    fileprivate func temporaryFile(size: off_t) -> Int32? {
        var template = Array(temporaryDirectory.appending(path: "osmates-counters-XXXXXX").path.utf8CString)
        let file = mkstemp(&template)
        guard file >= 0 else { return nil }
        unlink(template)
        return ftruncate(file, size) == 0 ? file : nil
    }
}

extension VirglRendererTests {
    // A guest's bytes can crash the compiler in its context's process: the context ends alone, and the guest's others,
    // its OpenGL and the server go on.
    @Test(.enabled(if: VenusBundle.server != nil)) func aContextThatEndsLeavesTheOthers() throws {
        let folder = try #require(ANGLELibraries.folder)
        let server = try #require(VenusBundle.server)
        let made = Made()
        let gpu = VirglGPU(width: 1280, height: 800, edid: nil, hostVisible: true)
        try gpu.start {
            let renderer = try VirglRenderer(libraries: folder, renderServer: server)
            made.process = renderer.renderServerProcess
            return renderer
        }
        defer { gpu.stop() }
        gpu.driverReady(features: .offered)
        let region = FakeGPUSharedMemory(size: 1 << 22)
        region.update { $0.answersAtOnce = true }
        gpu.attach(sharedMemory: region)
        let ram = TestRAM()
        let process = try #require(made.process)
        func type(_ request: GPURequest) throws -> UInt32 { R.type(of: try send(gpu, request, ram: ram)) }
        func answers(_ context: UInt32, fence: UInt64) throws -> Bool {
            let done = try send(gpu, R.submit(context, [], fence: fence, ring: 0), ram: ram)
            return R.type(of: done) == 0x1100 && R.fence(of: done) == fence
        }

        #expect(try type(R.contextCreate(1, name: "crashing", contextInit: 4)) == 0x1100)
        let first = try #require(process.contextProcesses.first)
        #expect(process.contextProcesses.count == 1)
        #expect(try type(R.contextCreate(2, name: "other", contextInit: 4)) == 0x1100)
        #expect(try type(R.contextCreate(3, contextInit: 2)) == 0x1100)
        #expect(try type(R.createBlob(10, flags: 1, blob: 0, size: 16384, context: 1)) == 0x1100)
        #expect(try type(R.mapBlob(10, at: 0)) == 0x1106)
        #expect(try answers(1, fence: 1 << 41) && answers(2, fence: (1 << 41) + 1))

        kill(first, SIGKILL)
        #expect(RenderServerTests.waitUntil { RenderServerTests.isGone(first) }, "the server reaped it")
        // The guest's driver waits for no answer that never comes.
        _ = try send(gpu, R.submit(1, [], fence: (1 << 41) + 2, ring: 0), ram: ram)
        #expect(try type(R.createBlob(11, flags: 1, blob: 0, size: 16384, context: 1)) != 0x1100)
        let mapped = try #require(region.current.mapped[0].flatMap { UnsafeMutableRawPointer(bitPattern: $0.address) })
        mapped.storeBytes(of: 7, as: UInt8.self)

        #expect(try answers(2, fence: (1 << 41) + 3))
        #expect(try type(R.createBlob(12, flags: 1, blob: 0, size: 16384, context: 2)) == 0x1100)
        #expect(try answers(3, fence: (1 << 41) + 4))
        #expect(!process.hasEnded)
        #expect(try type(R.request(R.header(0x0201, context: 1))) == 0x1100)
        #expect(try type(R.contextCreate(4, name: "next", contextInit: 4)) == 0x1100)
        #expect(try answers(4, fence: (1 << 41) + 5))
    }
}
