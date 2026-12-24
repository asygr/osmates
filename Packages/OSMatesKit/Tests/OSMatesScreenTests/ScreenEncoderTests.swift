import CoreGraphics
import CoreVideo
import Darwin
import Foundation
import OSMatesDomain
import OSMatesExpectations
import OSMatesScreenWire
import OSMatesTesting
import OSMatesVideo
import Synchronization
import Testing

@testable import OSMatesScreen

// A hosted runner is a virtual Mac, which has no hardware encoder.
private let runsInVirtualMac: Bool = {
    var present: Int32 = 0
    var size = MemoryLayout<Int32>.size
    return sysctlbyname("kern.hv_vmm_present", &present, &size, nil, 0) == 0 && present != 0
}()

@Suite struct VideoCodecNameTests {
    @Test(arguments: [
        (VideoCodec.h264, [1, 0x64, 0x0C, 0x28, 0xFF] as [UInt8], "avc1.640c28"),
        (.hevc, [1, 1, 0x60, 0, 0, 0, 0xB0, 0, 0, 0, 0, 0, 120], "hvc1.1.6.L120.B0"),
        (.hevc, [1, 0x22, 0x20, 0, 0, 0, 0x90, 1, 0, 0, 0, 0, 93], "hvc1.2.4.H93.90.1"),
    ])
    func aRecordNamesItsCodec(_ codec: VideoCodec, _ record: [UInt8], _ name: String) {
        #expect(codec.name(of: Data(record)) == name)
        #expect(codec.name(of: Data(record.prefix(3))) == nil)
    }
}

// This Mac's encoder from the canvas to a viewer's decoder.
@Suite(.timeLimit(.minutes(1)), .serialized, .enabled(if: !runsInVirtualMac, "A virtual Mac has no hardware encoder."))
struct ScreenEncoderTests {
    // Brightest, darkest, and the greys and colours in which another curve or matrix shows most.
    private static let colours: [(red: Int, green: Int, blue: Int)] = [
        (255, 255, 255), (0, 0, 0), (32, 32, 32), (64, 64, 64), (128, 128, 128), (200, 200, 200), (255, 0, 0),
        (0, 255, 0), (0, 0, 255), (30, 120, 200), (200, 80, 40), (16, 60, 24),
    ]

    private static func patches(_ width: Int, _ height: Int) throws -> CGImage {
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try #require(
            CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                space: space,
                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        let side = width / colours.count
        for (index, colour) in colours.enumerated() {
            context.setFillColor(
                CGColor(
                    srgbRed: Double(colour.red) / 255, green: Double(colour.green) / 255,
                    blue: Double(colour.blue) / 255, alpha: 1))
            context.fill(CGRect(x: index * side, y: 0, width: side, height: height))
        }
        return try #require(context.makeImage())
    }

    private static func encoded(
        _ buffer: CVPixelBuffer, _ encoder: ScreenEncoder, at seconds: Double, key: Bool, quantizer: Int
    ) async throws -> EncodedPicture {
        let made = Mutex<EncodedPicture??>(.none)
        try encoder.encode(buffer, at: seconds, key: key, quantizer: quantizer) { picture in
            made.withLock { $0 = .some(picture) }
        }
        try await eventually { made.withLock { $0 != nil } }
        return try #require(made.withLock { $0 ?? nil })
    }

    @Test(arguments: VideoCodec.allCases) func coloursComeOutAsTheGuestDrewThem(_ codec: VideoCodec) async throws {
        let (width, height) = (768, 256)
        let canvas = ViewCanvasBuffer()
        canvas.draw(try Self.patches(width, height))
        let settings = PictureEncoderSettings(codec: codec, width: width, height: height)
        let encoder = try ScreenEncoder(settings, bitRate: 20e6, frameRate: 60)
        let buffer = try #require(try canvas.withCanvas { try encoder.picture(of: $0) })
        let picture = try await Self.encoded(buffer, encoder, at: 1, key: true, quantizer: 20)
        let format = try #require(picture.format)
        #expect(picture.isKey && VideoCodec(name: format.codec) == codec)

        let decoder = ScreenDecoder()
        #expect(
            decoder.configure(codec.type, atom: codec.atom, record: format.record, width: width, height: height))
        let shown = Mutex<ScreenDecoder.Pixels?>(nil)
        decoder.decode(picture.data) { image in
            let pixels = image.map(ScreenDecoder.pixels)
            shown.withLock { $0 = pixels }
        }
        try await eventually { shown.withLock { $0 != nil } }
        let read = try #require(shown.withLock { $0 })
        for (index, colour) in Self.colours.enumerated() {
            let made = read(index * width / Self.colours.count + 32, height / 2)
            let apart =
                [made.red - colour.red, made.green - colour.green, made.blue - colour.blue].map(abs).max() ?? 255
            #expect(apart <= 4, "\(colour) came out as \(made)")
        }
        encoder.invalidate()
    }

    @Test func aKeyFrameComesOnlyWhenAskedForAndACoarserOneIsSmaller() async throws {
        let picture = TestPicture(.pages, width: 1280, height: 800)
        let canvas = ViewCanvasBuffer()
        let settings = PictureEncoderSettings(codec: .h264, width: 1280, height: 800)
        let encoder = try ScreenEncoder(settings, bitRate: 5e6, frameRate: 60)
        var sizes: [Int] = []
        for (number, quantizer) in [(1, 22), (2, 22), (3, 42), (4, 42)] {
            canvas.draw(try #require(picture.draw(number)))
            let buffer = try #require(try canvas.withCanvas { try encoder.picture(of: $0) })
            let made = try await Self.encoded(
                buffer, encoder, at: Double(number), key: number == 1 || number == 4, quantizer: quantizer)
            #expect(made.isKey == (number == 1 || number == 4) && (made.format != nil) == made.isKey)
            sizes.append(made.data.count)
        }
        #expect(sizes[2] * 2 < sizes[1], "\(sizes)")
        encoder.invalidate()
    }
}
