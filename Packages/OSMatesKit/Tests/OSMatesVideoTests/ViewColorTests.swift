import CoreMedia
import CoreVideo
import Foundation
import OSMatesDomain
import Synchronization
import Testing
import VideoToolbox

@testable import OSMatesVideo

// A view shows the machine's sRGB values: every step from its canvas to the decoded pixels names the same curve
// (ADR-0174).
@Suite(.timeLimit(.minutes(1))) struct ViewColorTests {
    static let size = ViewPixels(width: 320, height: 240)

    struct Paint: Sendable, CustomTestStringConvertible {
        let red: UInt8
        let green: UInt8
        let blue: UInt8

        static func grey(_ shade: UInt8) -> Paint { Paint(red: shade, green: shade, blue: shade) }

        var testDescription: String { "\(red) \(green) \(blue)" }

        // BT.709's matrix in video range.
        var yCbCr: [Int] {
            let (red, green, blue) = (Double(red) / 255, Double(green) / 255, Double(blue) / 255)
            let luma = 0.2126 * red + 0.7152 * green + 0.0722 * blue
            return [16 + 219 * luma, 128 + 224 * (blue - luma) / 1.8556, 128 + 224 * (red - luma) / 1.5748]
                .map { Int($0.rounded()) }
        }
    }

    // Dark ones above all, where BT.709's curve and sRGB's differ most, and colours, which another matrix changes.
    static let paints =
        [0, 16, 31, 41, 64, 128, 200, 255].map(Paint.grey) + [
            Paint(red: 120, green: 20, blue: 20), Paint(red: 20, green: 120, blue: 20),
            Paint(red: 20, green: 20, blue: 120), Paint(red: 230, green: 60, blue: 20),
        ]

    static func rect(_ paint: Paint, _ format: CapturePixelFormat) -> CaptureRect {
        let count = size.width * size.height
        let parts = paint.yCbCr.map { UInt8($0) }
        let pixels =
            switch format {
            case .bgra:
                Data(Array(repeating: [paint.blue, paint.green, paint.red, 255], count: count).joined())
            case .yuv420v:
                Data(repeating: parts[0], count: count)
                    + Data(Array(repeating: [parts[1], parts[2]], count: count / 4).joined())
            }
        return CaptureRect(x: 0, y: 0, width: size.width, height: size.height, pixels: pixels)
    }

    // One key frame of the canvas, as the viewer gets it.
    static func encoded(_ canvas: ViewCanvasBuffer) async throws -> CMSampleBuffer {
        let (results, end) = AsyncStream.makeStream(of: LowLatencyEncoder.Encoded.self)
        let encoder = try LowLatencyEncoderTests.encoder(
            width: size.width, height: size.height, bitRate: 8_000_000, generation: 1
        ) { end.yield($0) }
        defer { encoder.invalidate() }
        #expect(try canvas.withCanvas { try encoder.encode($0, reservation: 1, keyFrame: true) } != nil)
        var iterator = results.makeAsyncIterator()
        let output = try #require(await iterator.next()).result.get()
        let parameterSets = try #require(output.parameterSets)
        return try #require(
            ViewSamples.sample(
                of: ViewFrame(
                    sequence: 1, epoch: DisplayEpoch(rawValue: 1), display: size, mode: size, isKeyFrame: true,
                    data: output.data),
                format: ViewStreamFormat(size: size, parameterSets: parameterSets), at: .zero))
    }

    static func decoded(_ sample: CMSampleBuffer) throws -> CVPixelBuffer {
        let format = try #require(CMSampleBufferGetFormatDescription(sample))
        var made: VTDecompressionSession?
        let attributes =
            [kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange] as CFDictionary
        VTDecompressionSessionCreate(
            allocator: nil, formatDescription: format, decoderSpecification: nil, imageBufferAttributes: attributes,
            outputCallback: nil, decompressionSessionOut: &made)
        let session = try #require(made)
        defer { VTDecompressionSessionInvalidate(session) }
        nonisolated(unsafe) var image: CVPixelBuffer?
        VTDecompressionSessionDecodeFrame(session, sampleBuffer: sample, flags: [], infoFlagsOut: nil) {
            _, _, buffer, _, _ in image = buffer
        }
        VTDecompressionSessionWaitForAsynchronousFrames(session)
        return try #require(image)
    }

    static func middle(_ buffer: CVPixelBuffer) throws -> [Int] {
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        func byte(_ plane: Int, _ column: Int) throws -> Int {
            let base = try #require(CVPixelBufferGetBaseAddressOfPlane(buffer, plane))
            let row = CVPixelBufferGetHeightOfPlane(buffer, plane) / 2
            let offset = row * CVPixelBufferGetBytesPerRowOfPlane(buffer, plane) + column
            return Int(base.load(fromByteOffset: offset, as: UInt8.self))
        }
        return [try byte(0, size.width / 2), try byte(1, size.width / 2), try byte(1, size.width / 2 + 1)]
    }

    // The decoded picture as a display in sRGB shows it.
    static func shown(_ buffer: CVPixelBuffer) throws -> [Int] {
        var made: CVPixelBuffer?
        CVPixelBufferCreate(nil, size.width, size.height, kCVPixelFormatType_32BGRA, nil, &made)
        let screen = try #require(made)
        CVBufferSetAttachment(
            screen, kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_709_2, .shouldPropagate)
        CVBufferSetAttachment(
            screen, kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_sRGB, .shouldPropagate)
        var transferSession: VTPixelTransferSession?
        VTPixelTransferSessionCreate(allocator: nil, pixelTransferSessionOut: &transferSession)
        let transfer = try #require(transferSession)
        #expect(VTPixelTransferSessionTransferImage(transfer, from: buffer, to: screen) == noErr)
        CVPixelBufferLockBaseAddress(screen, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(screen, .readOnly) }
        let base = try #require(CVPixelBufferGetBaseAddress(screen))
        let pixel = size.height / 2 * CVPixelBufferGetBytesPerRow(screen) + size.width / 2 * 4
        return [2, 1, 0].map { Int(base.load(fromByteOffset: pixel + $0, as: UInt8.self)) }
    }

    static func differ(_ left: [Int], _ right: [Int], by most: Int) -> Bool {
        zip(left, right).contains { abs($0 - $1) > most }
    }

    @Test(arguments: [CapturePixelFormat.bgra, .yuv420v], paints)
    func aPaintComesOutOfTheDecoderAsTheMachineDrewIt(_ format: CapturePixelFormat, _ paint: Paint) async throws {
        let canvas = ViewCanvasBuffer()
        try #require(canvas.reset(to: Self.size, format: format))
        canvas.apply([Self.rect(paint, format)], format: format)
        let picture = try Self.decoded(await Self.encoded(canvas))
        let parts = try Self.middle(picture)
        #expect(!Self.differ(parts, paint.yCbCr, by: 1), "\(parts), not \(paint.yCbCr)")
        let shown = try Self.shown(picture)
        // One step of chroma is two of blue.
        let most = paint.red == paint.blue && paint.red == paint.green ? 2 : 4
        #expect(!Self.differ(shown, [Int(paint.red), Int(paint.green), Int(paint.blue)], by: most), "\(shown)")
    }

    @Test func theViewersFormatNamesBT709PixelsWithSRGBsCurve() async throws {
        let canvas = ViewCanvasBuffer()
        try #require(canvas.reset(to: Self.size, format: .bgra))
        canvas.apply([Self.rect(.grey(41), .bgra)], format: .bgra)
        let sample = try await Self.encoded(canvas)
        let format = try #require(CMSampleBufferGetFormatDescription(sample))
        let named = [
            kCMFormatDescriptionExtension_ColorPrimaries, kCMFormatDescriptionExtension_TransferFunction,
            kCMFormatDescriptionExtension_YCbCrMatrix,
        ].map { CMFormatDescriptionGetExtension(format, extensionKey: $0) as? String }
        #expect(
            named == [
                kCMFormatDescriptionColorPrimaries_ITU_R_709_2 as String,
                kCMFormatDescriptionTransferFunction_sRGB as String,
                kCMFormatDescriptionYCbCrMatrix_ITU_R_709_2 as String,
            ])
    }
}
