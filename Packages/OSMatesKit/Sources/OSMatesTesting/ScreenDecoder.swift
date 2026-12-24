import CoreGraphics
import CoreMedia
import CoreVideo
import Foundation
import VideoToolbox

// Decodes a screen's frames as a viewer does, and tells when each is there.
//
// @unchecked: the session is VideoToolbox's, and one thread at a time configures and decodes.
public final class ScreenDecoder: @unchecked Sendable {
    private var session: VTDecompressionSession?
    private var format: CMVideoFormatDescription?

    public init() {}

    deinit { session.map(VTDecompressionSessionInvalidate) }

    // `atom` is avcC or hvcC, `record` what it holds.
    public func configure(_ codec: CMVideoCodecType, atom: String, record: Data, width: Int, height: Int) -> Bool {
        session.map(VTDecompressionSessionInvalidate)
        session = nil
        let extensions: [CFString: Any] = [
            kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms: [atom: record],
            kCMFormatDescriptionExtension_ColorPrimaries: kCMFormatDescriptionColorPrimaries_ITU_R_709_2,
            // VideoToolbox writes BT.709 into the stream even when told sRGB, so the format says it.
            kCMFormatDescriptionExtension_TransferFunction: kCMFormatDescriptionTransferFunction_sRGB,
            kCMFormatDescriptionExtension_YCbCrMatrix: kCMFormatDescriptionYCbCrMatrix_ITU_R_709_2,
        ]
        CMVideoFormatDescriptionCreate(
            allocator: nil, codecType: codec, width: Int32(width), height: Int32(height),
            extensions: extensions as CFDictionary, formatDescriptionOut: &format)
        guard let format else { return false }
        let attributes: [CFString: Any] = [
            kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
            kCVPixelBufferIOSurfacePropertiesKey: [CFString: Any](),
        ]
        VTDecompressionSessionCreate(
            allocator: nil, formatDescription: format, decoderSpecification: nil,
            imageBufferAttributes: attributes as CFDictionary, outputCallback: nil, decompressionSessionOut: &session)
        if let session {
            VTSessionSetProperty(session, key: kVTDecompressionPropertyKey_RealTime, value: kCFBooleanTrue)
        }
        return session != nil
    }

    public func decode(_ data: Data, done: @escaping @Sendable (CVPixelBuffer?) -> Void) {
        guard let session, let format, let block = try? CMBlockBuffer(length: data.count, flags: .assureMemoryNow),
            (try? data.withUnsafeBytes { try block.replaceDataBytes(with: $0) }) != nil,
            let sample = try? CMSampleBuffer(
                dataBuffer: block, formatDescription: format, numSamples: 1, sampleTimings: [],
                sampleSizes: [data.count])
        else { return done(nil) }
        let status = VTDecompressionSessionDecodeFrame(
            session, sampleBuffer: sample, flags: [._EnableAsynchronousDecompression, ._1xRealTimePlayback],
            infoFlagsOut: nil
        ) { _, _, image, _, _ in done(image) }
        if status != noErr { done(nil) }
    }

    // Which test picture it is.
    public static func read(_ buffer: CVPixelBuffer) -> (number: Int, isDown: Bool)? {
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddressOfPlane(buffer, 0) else { return nil }
        let row = CVPixelBufferGetBytesPerRowOfPlane(buffer, 0)
        return TestPicture.read { x, y in base.load(fromByteOffset: y * row + x, as: UInt8.self) }
    }

    // A picture's pixels in sRGB, as a screen shows them.
    public typealias Pixels = @Sendable (_ x: Int, _ y: Int) -> (red: Int, green: Int, blue: Int)

    public static func pixels(_ buffer: CVPixelBuffer) -> Pixels {
        let (width, height) = (CVPixelBufferGetWidth(buffer), CVPixelBufferGetHeight(buffer))
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        var image: CGImage?
        VTCreateCGImageFromCVPixelBuffer(buffer, options: nil, imageOut: &image)
        pixels.withUnsafeMutableBytes { bytes in
            guard let image, let space = CGColorSpace(name: CGColorSpace.sRGB) else { return }
            CGContext(
                data: bytes.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)?
                .draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        }
        return { [pixels] x, y in
            let at = (y * width + x) * 4
            return (Int(pixels[at]), Int(pixels[at + 1]), Int(pixels[at + 2]))
        }
    }
}
