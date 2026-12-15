import Foundation
import OSMatesTesting
import OSMatesVirgl
import Testing

@testable import OSMatesGPU

// What Venus hands to the host's Vulkan driver stays inside the objects it names: a command that goes past one ends its
// context, and those up to the edge go through. In the renderer's serialized suite, as one renderer lives at a time.
extension VirglRendererTests {
    @Test(.enabled(if: VenusBundle.server != nil)) func keepsVenusCommandsInsideTheirObjects() throws {
        typealias V = VenusCommands
        let folder = try #require(ANGLELibraries.folder)
        let server = try #require(VenusBundle.server)
        let gpu = VirglGPU(width: 1280, height: 800, edid: nil, hostVisible: true)
        try gpu.start { try VirglRenderer(libraries: folder, renderServer: server) }
        defer { gpu.stop() }
        gpu.driverReady(features: .offered)
        let region = FakeGPUSharedMemory(size: 1 << 22)
        region.update { $0.answersAtOnce = true }
        gpu.attach(sharedMemory: region)
        let ram = TestRAM()
        var fence: UInt64 = 1 << 43
        var next: UInt32 = 0

        // Runs the commands in a context of their own with a device 3, a command buffer 33 being recorded, a pool 40 of 8
        // queries, and a set 45 of layout 41: 4 uniform buffers at binding 0, 4 more at 1 and 2 storage buffers at 2.
        func survives(_ commands: [UInt32]) throws -> Bool {
            next += 1
            let context = next
            let stream = 100 + context
            #expect(
                R.type(of: try send(gpu, R.contextCreate(context, name: "range-\(context)", contextInit: 4), ram: ram))
                    == 0x1100)
            defer { _ = try? send(gpu, R.request(R.header(0x0201, context: context)), ram: ram) }
            #expect(
                R.type(
                    of: try send(
                        gpu, R.createBlob(stream, flags: 1, blob: 0, size: 16384, context: context), ram: ram))
                    == 0x1100)
            let offset = UInt64(context - 1) * 16384
            #expect(R.type(of: try send(gpu, R.mapBlob(stream, at: offset), ram: ram)) == 0x1106)
            let address = try #require(region.current.mapped[offset]?.address)
            let reply = try #require(UnsafeMutableRawPointer(bitPattern: address))

            func run(_ commands: [UInt32]) throws -> Bool {
                fence += 1
                return R.type(of: try send(gpu, R.submit(context, commands, fence: fence, ring: 0), ram: ram)) == 0x1100
            }
            func succeeds(_ command: [UInt32]) throws -> Bool {
                reply.initializeMemory(as: UInt8.self, repeating: 0, count: 64)
                guard try run(V.seekReply() + command) else { return false }
                return reply.loadUnaligned(as: UInt32.self) == command[0]
                    && reply.loadUnaligned(fromByteOffset: 4, as: Int32.self) == 0
            }

            let bindings =
                V.layoutBinding(0, type: 6, count: 4) + V.layoutBinding(1, type: 6, count: 4)
                + V.layoutBinding(2, type: 7, count: 2)
            #expect(try run(V.replyStream(stream, size: 16384)))
            for command in [
                V.instance(1), V.physicalDevices(instance: 1, ids: [2]), V.device(3, physicalDevice: 2),
                V.buffer(31, device: 3, size: 4096, usage: 0x32), V.allocate(10, device: 3, size: 65536, type: 0),
                V.bind(buffer: 31, memory: 10, device: 3), V.commandPool(32, device: 3),
                V.commandBuffer(33, pool: 32, device: 3), V.begin(33), V.queryPool(40, device: 3, count: 8),
                V.setLayout(41, device: 3, bindings: bindings, count: 3), V.pipelineLayout(42, device: 3, sets: [41]),
                V.descriptorPool(43, device: 3, sets: 1, sizes: [(6, 8), (7, 2)]),
                V.descriptorSet(45, pool: 43, layout: 41, device: 3),
            ] {
                #expect(try succeeds(command), "command \(command[0]) of the setup")
            }
            // A context that ends answers no fence, and its next submit is refused once its process is gone.
            let deadline = ContinuousClock.now + .seconds(20)
            var wanted = commands + V.seekReply() + V.commandPool(60, device: 3)
            while ContinuousClock.now < deadline {
                fence += 1
                let replies = Replies()
                let submit = R.submit(context, wanted, fence: fence, ring: 0)
                gpu.execute(submit, on: .control, backing: ram.regions(of: submit), reply: replies.take)
                if replies.arrived.wait(timeout: .now() + 2) == .success {
                    return R.type(of: replies.last.get()) == 0x1100
                }
                wanted = V.seekReply()
            }
            Issue.record("context \(context) neither goes on nor ends")
            return false
        }

        let pass =
            V.colorImage(80, device: 3, layers: 2048) + V.allocate(81, device: 3, size: 1 << 25, type: 0)
            + V.bind(image: 80, memory: 81, device: 3) + V.colorView(82, of: 80, device: 3, layers: 2048)
            + V.renderPass(83, device: 3, from: .max, to: 0)
            + V.framebuffer(84, device: 3, pass: 83, view: 82, layers: 2048)
            + V.begin(pass: 83, framebuffer: 84, of: 33)
        let inside: [(String, [UInt32])] = [
            ("the last query", V.resetQueries(of: 33, pool: 40, first: 7, count: 1)),
            ("no query at the end", V.resetQueries(of: 33, pool: 40, first: 8, count: 0)),
            ("the results of every query", V.queryResults(pool: 40, device: 3, count: 8, size: 64, stride: 8)),
            ("results with a wide stride", V.queryResults(pool: 40, device: 3, count: 2, size: 72, stride: 64)),
            ("a whole binding", V.write(set: 45, binding: 0, element: 0, count: 4, type: 6, buffer: 31)),
            ("into the next binding", V.write(set: 45, binding: 0, element: 2, count: 6, type: 6, buffer: 31)),
            ("the last element", V.write(set: 45, binding: 2, element: 1, count: 1, type: 7, buffer: 31)),
            ("every push constant", V.pushConstants(of: 33, layout: 42, offset: 0, size: 128)),
            ("the last viewport", V.viewport(of: 33, first: 15, count: 1)),
            ("the set", V.bindSets(of: 33, layout: 42, first: 0, sets: [45])),
            ("a timestamp", V.queryPool(70, device: 3, count: 1, type: 2) + V.timestamp(of: 33, pool: 70, query: 0)),
            ("the largest variable count", V.setLayout(70, device: 3, variable: (binding: 0, count: 1 << 26))),
            ("a dependency on what comes before", V.renderPass(70, device: 3, from: .max, to: 0)),
            ("a view-local dependency", V.renderPass(70, device: 3, from: 0, to: 0, viewLocal: true)),
            ("a clear of every layer", pass + V.clear(of: 33, rects: [(0, 2048)])),
            ("clears of the first and the last layer", pass + V.clear(of: 33, rects: [(0, 1), (2047, 1)])),
            (
                "more clears than go in one draw",
                pass + V.clear(of: 33, rects: [(0, 2048), (0, 2048)] + (0..<3000).map { ($0 % 2048, 1) })
            ),
        ]
        for (name, commands) in inside {
            #expect(try survives(commands), "\(name)")
        }
        #expect(gpu.counters.lostContexts == 0, "\(gpu.counters)")

        let outside: [(String, [UInt32])] = [
            ("a query past the pool", V.resetQueries(of: 33, pool: 40, first: 8, count: 1)),
            ("queries that wrap", V.resetQueries(of: 33, pool: 40, first: .max, count: 2)),
            ("results past the reply", V.queryResults(pool: 40, device: 3, count: 8, size: 64, stride: 16)),
            ("results with a huge stride", V.queryResults(pool: 40, device: 3, count: 2, size: 16, stride: 1 << 62)),
            ("results past the pool", V.queryResults(pool: 40, device: 3, count: 9, size: 72, stride: 8)),
            ("an element past the binding", V.write(set: 45, binding: 2, element: 2, count: 1, type: 7, buffer: 31)),
            ("a huge element", V.write(set: 45, binding: 0, element: .max, count: 2, type: 6, buffer: 31)),
            ("into a binding of another type", V.write(set: 45, binding: 1, element: 3, count: 2, type: 6, buffer: 31)),
            ("a binding it has not", V.write(set: 45, binding: 3, element: 0, count: 1, type: 6, buffer: 31)),
            ("push constants past the limit", V.pushConstants(of: 33, layout: 42, offset: 1 << 16, size: 4)),
            ("a viewport past the limit", V.viewport(of: 33, first: 1000, count: 1)),
            ("a set past the layout", V.bindSets(of: 33, layout: 42, first: 1, sets: [45])),
            ("a subpass without a pass", V.nextSubpass(of: 33)),
            ("a timestamp into occlusion queries", V.timestamp(of: 33, pool: 40, query: 0)),
            ("queries of a type it doesn't offer", V.queryPool(70, device: 3, count: 1, type: 1_000_150_000)),
            (
                "descriptors of a type it doesn't offer",
                V.setLayout(70, device: 3, bindings: V.layoutBinding(0, type: 1_000_150_000, count: 1), count: 1)
            ),
            (
                "more descriptors than a set holds",
                V.setLayout(70, device: 3, bindings: V.layoutBinding(0, type: 6, count: .max), count: 1)
            ),
            ("a dependency on a subpass it has not", V.renderPass(70, device: 3, from: 1, to: 0)),
            ("a view-local one on what comes before", V.renderPass(70, device: 3, from: .max, to: 0, viewLocal: true)),
            ("a view-local one on what comes after", V.renderPass(70, device: 3, from: 0, to: .max, viewLocal: true)),
            ("a clear past the last layer", pass + V.clear(of: 33, rects: [(2047, 2)])),
            ("clears of more layers than there are", pass + V.clear(of: 33, rects: [(0, 1), (0, .max)])),
            ("a clear of layers that wrap", pass + V.clear(of: 33, rects: [(0, 1), (.max, 2)])),
        ]
        for (name, commands) in outside {
            #expect(try !survives(commands), "\(name)")
        }
        #expect(gpu.counters.lostContexts == outside.count, "\(gpu.counters)")
    }
}

extension VenusCommands {
    static func buffer(_ id: UInt64, device: UInt64, size: UInt64, usage: UInt32) -> [UInt32] {
        header(createBuffer) + u64(device) + u64(1) + [12] + u64(0) + [0] + u64(size) + [usage, 0, 0] + u64(0) + u64(0)
            + u64(1) + u64(id)
    }

    // Occlusion queries, or those of the type.
    static func queryPool(_ id: UInt64, device: UInt64, count: UInt32, type: UInt32 = 0) -> [UInt32] {
        header(47) + u64(device) + u64(1) + [11] + u64(0) + [0, type, count, 0] + u64(0) + u64(1) + u64(id)
    }

    static func timestamp(of commandBuffer: UInt64, pool: UInt64, query: UInt32) -> [UInt32] {
        header(130, reply: false) + u64(commandBuffer) + [1] + u64(pool) + [query]
    }

    // 64 bit values with no wait, from the first query on.
    static func queryResults(pool: UInt64, device: UInt64, count: UInt32, size: UInt64, stride: UInt64) -> [UInt32] {
        header(49) + u64(device) + u64(pool) + [0, count] + u64(size) + u64(size) + u64(stride) + [1]
    }

    static func resetQueries(of commandBuffer: UInt64, pool: UInt64, first: UInt32, count: UInt32) -> [UInt32] {
        header(129, reply: false) + u64(commandBuffer) + u64(pool) + [first, count]
    }

    // For every stage, without immutable samplers.
    static func layoutBinding(_ binding: UInt32, type: UInt32, count: UInt32) -> [UInt32] {
        [binding, type, count, 0x3F] + u64(0)
    }

    static func setLayout(_ id: UInt64, device: UInt64, bindings: [UInt32], count: UInt32) -> [UInt32] {
        header(72) + u64(device) + u64(1) + [32] + u64(0) + [0, count] + u64(UInt64(count)) + bindings + u64(0)
            + u64(1) + u64(id)
    }

    // One binding of uniform buffers, whose count a set may lower.
    static func setLayout(_ id: UInt64, device: UInt64, variable: (binding: UInt32, count: UInt32)) -> [UInt32] {
        let flags: [UInt32] = u64(1) + [1_000_161_000] + u64(0) + [1] + u64(1) + [8]
        return header(72) + u64(device) + u64(1) + [32] + flags + [0, 1] + u64(1)
            + layoutBinding(variable.binding, type: 6, count: variable.count) + u64(0) + u64(1) + u64(id)
    }

    // 128 bytes of push constants for every stage.
    static func pipelineLayout(_ id: UInt64, device: UInt64, sets: [UInt64]) -> [UInt32] {
        header(68) + u64(device) + u64(1) + [30] + u64(0) + [0, UInt32(sets.count)] + u64(UInt64(sets.count))
            + sets.flatMap(u64) + [1] + u64(1) + [0x3F, 0, 128] + u64(0) + u64(1) + u64(id)
    }

    static func descriptorPool(_ id: UInt64, device: UInt64, sets: UInt32, sizes: [(UInt32, UInt32)]) -> [UInt32] {
        header(74) + u64(device) + u64(1) + [33] + u64(0) + [0, sets, UInt32(sizes.count)] + u64(UInt64(sizes.count))
            + sizes.flatMap { [$0.0, $0.1] } + u64(0) + u64(1) + u64(id)
    }

    static func descriptorSet(_ id: UInt64, pool: UInt64, layout: UInt64, device: UInt64) -> [UInt32] {
        header(77) + u64(device) + u64(1) + [34] + u64(0) + u64(pool) + [1] + u64(1) + u64(layout) + u64(1) + u64(id)
    }

    // The first 16 bytes of the buffer, for each of them.
    static func write(
        set: UInt64, binding: UInt32, element: UInt32, count: UInt32, type: UInt32, buffer: UInt64
    ) -> [UInt32] {
        let info = u64(buffer) + u64(0) + u64(16)
        let write: [UInt32] =
            [35] + u64(0) + u64(set) + [binding, element, count, type] + u64(0)
            + u64(UInt64(count)) + (0..<count).flatMap { _ in info } + u64(0)
        return header(79, reply: false) + u64(3) + [1] + u64(1) + write + [0] + u64(0)
    }

    static func pushConstants(of commandBuffer: UInt64, layout: UInt64, offset: UInt32, size: UInt32) -> [UInt32] {
        header(132, reply: false) + u64(commandBuffer) + u64(layout) + [0x3F, offset, size] + u64(UInt64(size))
            + [UInt32](repeating: 0, count: Int(size) / 4)
    }

    static func viewport(of commandBuffer: UInt64, first: UInt32, count: UInt32) -> [UInt32] {
        let viewport = [0, 0, 64, 64, 0, 1].map { Float($0).bitPattern }
        return header(94, reply: false) + u64(commandBuffer) + [first, count] + u64(UInt64(count))
            + (0..<count).flatMap { _ in viewport }
    }

    // For graphics, without dynamic offsets.
    static func bindSets(of commandBuffer: UInt64, layout: UInt64, first: UInt32, sets: [UInt64]) -> [UInt32] {
        header(103, reply: false) + u64(commandBuffer) + [0] + u64(layout) + [first, UInt32(sets.count)]
            + u64(UInt64(sets.count)) + sets.flatMap(u64) + [0] + u64(0)
    }

    // 4 by 4, RGBA8.
    static func colorImage(_ id: UInt64, device: UInt64, layers: UInt32) -> [UInt32] {
        let fields: [UInt32] = [0, 1, 37, 4, 4, 1, 1, layers, 1, 0, 0x10, 0, 0] + u64(0) + [0]
        return header(createImage) + u64(device) + u64(1) + [14] + u64(0) + fields + u64(0) + u64(1) + u64(id)
    }

    static func colorView(_ id: UInt64, of image: UInt64, device: UInt64, layers: UInt32) -> [UInt32] {
        let fields: [UInt32] = [0] + u64(image) + [5, 37, 0, 0, 0, 0, 1, 0, 1, 0, layers]
        return header(57) + u64(device) + u64(1) + [15] + u64(0) + fields + u64(0) + u64(1) + u64(id)
    }

    // One subpass that draws into an RGBA8 attachment, and one dependency. A view-local one has a single view.
    static func renderPass(
        _ id: UInt64, device: UInt64, from source: UInt32, to destination: UInt32, viewLocal: Bool = false
    ) -> [UInt32] {
        let views: [UInt32] =
            u64(1) + [1_000_053_000] + u64(0) + [1] + u64(1) + [1, 1] + u64(1) + [0, 0] + u64(0)
        let attachments: [UInt32] = [1] + u64(1) + [0, 37, 1, 2, 0, 2, 1, 0, 2]
        let subpass: [UInt32] = [0, 0, 0] + u64(0) + [1] + u64(1) + [0, 2] + u64(0) + u64(0) + [0] + u64(0)
        let dependency: [UInt32] = [source, destination, 0x400, 0x400, 0x100, 0x100, viewLocal ? 2 : 0]
        return header(82) + u64(device) + u64(1) + [38] + (viewLocal ? views : u64(0)) + [0] + attachments + [1]
            + u64(1) + subpass + [1] + u64(1) + dependency + u64(0) + u64(1) + u64(id)
    }

    static func framebuffer(_ id: UInt64, device: UInt64, pass: UInt64, view: UInt64, layers: UInt32) -> [UInt32] {
        header(80) + u64(device) + u64(1) + [37] + u64(0) + [0] + u64(pass) + [1] + u64(1) + u64(view)
            + [4, 4, layers] + u64(0) + u64(1) + u64(id)
    }

    static func begin(pass: UInt64, framebuffer: UInt64, of commandBuffer: UInt64) -> [UInt32] {
        header(133, reply: false) + u64(commandBuffer) + u64(1) + [43] + u64(0) + u64(pass) + u64(framebuffer)
            + [0, 0, 4, 4, 0] + u64(0) + [0]
    }

    // The color attachment, in these layers of the whole area.
    static func clear(of commandBuffer: UInt64, rects: [(first: UInt32, count: UInt32)]) -> [UInt32] {
        let attachment: [UInt32] = [1, 0, 0, 2] + u64(4) + [0, 0, 0, 0]
        return header(121, reply: false) + u64(commandBuffer) + [1] + u64(1) + attachment + [UInt32(rects.count)]
            + u64(UInt64(rects.count)) + rects.flatMap { [0, 0, 4, 4, $0.first, $0.count] }
    }

    static func nextSubpass(of commandBuffer: UInt64) -> [UInt32] {
        header(134, reply: false) + u64(commandBuffer) + [0]
    }
}
