import Foundation
import OSMatesTesting
import OSMatesVirgl
import Testing

@testable import OSMatesGPU

extension VirglRendererTests {
    // Xorg's glamor draws subpixel text so: gl_FragColor, which writes to every buffer, and gl_SecondaryFragColorEXT.
    @Test(arguments: [(blends: true, pixel: [0, 255, 0, 0] as [UInt8]), (blends: false, pixel: [0, 0, 255, 255])])
    func blendsWithASecondColor(blends: Bool, pixel: [UInt8]) throws {
        let folder = try #require(ANGLELibraries.folder)
        let gpu = VirglGPU(width: 1280, height: 800, edid: nil)
        try gpu.start { try VirglRenderer(libraries: folder) }
        defer { gpu.stop() }
        let ram = TestRAM()
        typealias S = VirglStream

        #expect(R.type(of: try send(gpu, R.contextCreate(1), ram: ram)) == 0x1100)
        for resource in [
            R.create3D(8, bind: 1 << 1 | 1 << 3, width: 4, height: 1),
            R.create3D(10, target: 0, format: 64, bind: 1 << 4, width: 24, height: 1),
        ] {
            #expect(R.type(of: try send(gpu, resource, ram: ram)) == 0x1100)
        }
        for id: UInt32 in [8, 10] {
            let attach = R.request(R.header(0x0202, context: 1) + R.words(id, 0))
            #expect(R.type(of: try send(gpu, attach, ram: ram)) == 0x1100)
        }

        let vertex = """
            VERT
            DCL IN[0]
            DCL OUT[0], POSITION
            IMM[0] FLT32 {    0.0000,     1.0000,     0.0000,     0.0000}
            MOV OUT[0].xy, IN[0].xyxx
            MOV OUT[0].zw, IMM[0].xxxy
            END
            """
        let color = blends ? "0.0000,     0.0000,     0.0000,     0.0000" : "1.0000,     0.0000,     0.0000,     1.0000"
        let fragment = """
            FRAG
            PROPERTY FS_COLOR0_WRITES_ALL_CBUFS 1
            DCL OUT[0], COLOR
            DCL OUT[1], COLOR[1]
            IMM[0] FLT32 {    \(color)}
            IMM[1] FLT32 {    1.0000,     0.0000,     1.0000,     1.0000}
            MOV OUT[0], IMM[0]
            MOV OUT[1], IMM[1]
            END
            """
        let one: UInt32 = 1
        let invSrc1Color: UInt32 = 0x19
        let blend = 1 | one << 4 | invSrc1Color << 9 | one << 17 | invSrc1Color << 22

        var stream = S.command(1, 8, [1, 8, 1, 0, 0])
        stream += S.command(1, 1, [2, 0, 0, (blends ? blend : 0) | 0xF << 27] + [UInt32](repeating: 0, count: 7))
        stream += S.command(1, 3, [3, 0, 0, 0, 0])
        stream += S.command(1, 2, [4, 1 << 1 | 1 << 29] + S.floats(1) + [0, 0] + S.floats(1) + [0, 0, 0])
        stream += S.command(1, 5, [5, 0, 0, 0, 29])
        stream += S.shader(6, type: 0, vertex) + S.shader(7, type: 1, fragment)
        stream += S.command(2, 1, [2]) + S.command(2, 3, [3]) + S.command(2, 2, [4]) + S.command(2, 5, [5])
        stream += S.command(31, 0, [6, 0]) + S.command(31, 0, [7, 1])
        stream += S.command(5, 0, [1, 0, 1])
        stream += S.command(4, 0, [0] + S.floats(2, 0.5, 0.5, 2, 0.5, 0.5))
        stream += S.inlineWrite(10, S.floats(-1, -1, 3, -1, -1, 3))
        stream += S.command(6, 0, [8, 0, 10])
        stream += S.command(7, 0, [1 << 2] + S.floats(1, 1, 1, 1) + [0, 0, 0])
        stream += S.command(8, 0, [0, 3, 4, 0, 1, 0, 0, 0, 0, 0, 2, 0])
        #expect(R.type(of: try send(gpu, R.submit(1, stream, fence: 1), ram: ram)) == 0x1100)

        #expect(R.type(of: try send(gpu, R.attach(8, [(TestRAM.base, 4 * 4)]), ram: ram)) == 0x1100)
        let back = R.transfer3D(8, box: [0, 0, 0, 4, 1, 1], stride: 4 * 4, toHost: false)
        #expect(R.type(of: try send(gpu, back, ram: ram)) == 0x1100)
        #expect(Array(UnsafeRawBufferPointer(start: ram.bytes, count: 4)) == pixel)
        #expect(gpu.counters.lostContexts == 0 && gpu.counters.rendererErrors == 0)
    }
}
