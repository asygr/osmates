import Darwin
import Foundation
import OSMatesPlatform
import OSMatesTesting
import Testing

@testable import OSMatesGPU
@testable import OSMatesVirgl

// What a machine's contexts may hold in the Mac's memory together (ADR-0254).
struct ContextMemoryTests {
    @Test(
        arguments: [
            // physical, guest, Metal's working set, what the contexts may hold, in GiB
            (24, 8, 17, 12), (16, 8, 11, 4), (64, 8, 48, 48), (16, 12, 11, 2), (8, 6, 5, 2), (8, 8, 5, 2),
        ] as [(UInt64, UInt64, UInt64, UInt64)])
    func leavesTheGuestAndMacOSTheirs(physical: UInt64, guest: UInt64, workingSet: UInt64, limit: UInt64) {
        #expect(
            RenderServer.contextMemory(guest: guest << 30, physical: physical << 30, workingSet: workingSet << 30)
                == limit << 30)
    }

    @Test func takesAnyGuest() {
        #expect(RenderServer.contextMemory(guest: .max, physical: 8 << 30, workingSet: nil) == 2 << 30)
        #expect(RenderServer.contextMemory(guest: 4 << 30, physical: 16 << 30, workingSet: nil) == 8 << 30)
    }
}

extension VirglRendererTests {
    // The Vulkan loader with a thread in front that takes memory without end, but for 3 GiB, in a context named
    // "runaway".
    private static let runaway = """
        #include <crt_externs.h>
        #include <pthread.h>
        #include <string.h>
        #include <sys/mman.h>
        #include <unistd.h>

        static void *take(void *unused) {
            const size_t step = 16 << 20;
            for (size_t taken = 0; taken < (size_t)3 << 30; taken += step) {
                char *memory = mmap(NULL, step, PROT_READ | PROT_WRITE, MAP_ANON | MAP_PRIVATE, -1, 0);
                if (memory == MAP_FAILED)
                    break;
                memset(memory, 1, step);
                usleep(PAUSE);
            }
            return NULL;
        }

        __attribute__((constructor)) static void start(void) {
            char **arguments = *_NSGetArgv();
            for (int i = 1; i + 1 < *_NSGetArgc(); i++) {
                pthread_t thread;
                if (!strcmp(arguments[i], "--worker-context-name") && !strcmp(arguments[i + 1], "runaway"))
                    pthread_create(&thread, NULL, take, NULL);
            }
        }
        """

    // The context that passes the limit ends within a second, and the guest's others, its OpenGL and the server go on.
    // At 2.5 GiB a second and as fast as one thread can.
    @Test(.enabled(if: VenusBundle.server != nil), arguments: [6000, 0])
    func endsAContextThatTakesTooMuchMemory(pause: Int) throws {
        let folder = try #require(ANGLELibraries.folder)
        let bundle = FileManager.default.temporaryDirectory.appending(path: "osmates-runaway-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: bundle) }
        let server = try RenderServerBundle.make(in: bundle)
        let frameworks = server.executable.deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "Frameworks")
        let loader = frameworks.appending(path: "libvulkan.1.dylib")
        let real = frameworks.appending(path: "libvulkan.real.dylib")
        try FileManager.default.moveItem(at: loader, to: real)
        try RenderServerBundle.run("/usr/bin/install_name_tool", "-id", "@rpath/libvulkan.real.dylib", real.path)
        try RenderServerBundle.sign(real)
        let source = bundle.appending(path: "runaway.c")
        try Data(Self.runaway.utf8).write(to: source)
        try RenderServerBundle.run(
            "/usr/bin/xcrun", "clang", "-dynamiclib", "-DPAUSE=\(pause)", "-install_name", "@rpath/libvulkan.1.dylib",
            source.path, "-Wl,-reexport_library,\(real.path)", "-o", loader.path)

        let limit: UInt64 = 1 << 30
        let made = Made()
        let gpu = VirglGPU(width: 1280, height: 800, edid: nil, hostVisible: true)
        try gpu.start {
            let renderer = try VirglRenderer(libraries: folder, renderServer: server, contextMemory: limit)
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

        #expect(try type(R.contextCreate(1, name: "other", contextInit: 4)) == 0x1100)
        let other = try #require(process.contextProcesses.first)
        #expect(try type(R.contextCreate(2, contextInit: 2)) == 0x1100)
        #expect(try answers(1, fence: 1 << 41))
        #expect(try type(R.contextCreate(3, name: "runaway", contextInit: 4)) == 0x1100)
        let runaway = try #require(process.contextProcesses.first { $0 != other })

        let clock = ContinuousClock()
        var peak: UInt64 = 0
        var passed: ContinuousClock.Instant?
        let deadline = clock.now + .seconds(20)
        while !RenderServerTests.isGone(runaway), clock.now < deadline {
            peak = max(peak, ContextMemoryWatch.footprint(of: runaway) ?? 0)
            if passed == nil, peak > limit { passed = clock.now }
            usleep(1000)
        }
        #expect(RenderServerTests.isGone(runaway), "it held \(peak >> 20) MiB")
        if let passed { #expect(clock.now - passed < .seconds(1)) }
        #expect(peak < 2 * limit, "\(peak >> 20) MiB")

        #expect(try answers(1, fence: (1 << 41) + 1))
        #expect(try type(R.createBlob(10, flags: 1, blob: 0, size: 16384, context: 1)) == 0x1100)
        #expect(try answers(2, fence: (1 << 41) + 2))
        #expect(process.contextProcesses.contains(other) && !process.hasEnded)
        #expect(try type(R.contextCreate(4, name: "next", contextInit: 4)) == 0x1100)
        #expect(try answers(4, fence: (1 << 41) + 3))
    }
}
