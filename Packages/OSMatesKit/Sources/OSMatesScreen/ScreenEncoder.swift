import CoreMedia
import CoreVideo
import Foundation
import OSMatesScreenWire
import OSMatesVideo
import Synchronization
import VideoToolbox

struct EncodedPicture: Sendable {
    // With a key frame.
    struct Format: Hashable, Sendable {
        var codec: String
        var record: Data
    }

    var isKey: Bool
    var data: Data
    var format: Format?
}

// A screen's encoder session, which takes the canvas into a picture of its own format and size first, so the sender can
// look at it before it spends anything on it.
protocol PictureEncoder: AnyObject, Sendable {
    var settings: PictureEncoderSettings { get }
    func picture(of canvas: CVPixelBuffer) throws -> CVPixelBuffer
    // `done` gets nil for a frame the encoder dropped.
    func encode(
        _ picture: CVPixelBuffer, at seconds: Double, key: Bool, quantizer: Int,
        done: @escaping @Sendable (EncodedPicture?) -> Void
    ) throws
    func setBitRate(_ bitRate: Double)
    func invalidate()
}

struct PictureEncoderSettings: Hashable, Sendable {
    var codec: VideoCodec
    var width: Int
    var height: Int
}

// H.264 or HEVC on this Mac's hardware: low-latency rate control, no reordering, a key frame only when asked, and a
// quantizer with every frame.
//
// @unchecked: the sessions are VideoToolbox's, and one actor at a time makes pictures and encodes them.
final class ScreenEncoder: PictureEncoder, @unchecked Sendable {
    struct Failure: Error, CustomStringConvertible {
        let status: OSStatus
        var description: String { "the hardware encoder answered \(status)" }
    }

    let settings: PictureEncoderSettings
    private let session: VTCompressionSession
    private let transfer: VTPixelTransferSession
    private let isInvalidated = Mutex(false)
    private var lastTime = CMTime.negativeInfinity

    init(_ settings: PictureEncoderSettings, bitRate: Double, frameRate: Double) throws {
        self.settings = settings
        let specification: [CFString: Any] = [
            kVTVideoEncoderSpecification_EnableLowLatencyRateControl: true,
            kVTVideoEncoderSpecification_RequireHardwareAcceleratedVideoEncoder: true,
        ]
        let attributes: [CFString: Any] = [
            kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
            kCVPixelBufferIOSurfacePropertiesKey: [CFString: Any](),
        ]
        var made: VTCompressionSession?
        var status = VTCompressionSessionCreate(
            allocator: nil, width: Int32(settings.width), height: Int32(settings.height),
            codecType: settings.codec.type,
            encoderSpecification: specification as CFDictionary, imageBufferAttributes: attributes as CFDictionary,
            compressedDataAllocator: nil, outputCallback: nil, refcon: nil, compressionSessionOut: &made)
        guard let made else { throw Failure(status: status) }
        var pixels: VTPixelTransferSession?
        status = VTPixelTransferSessionCreate(allocator: nil, pixelTransferSessionOut: &pixels)
        guard let pixels else {
            VTCompressionSessionInvalidate(made)
            throw Failure(status: status)
        }
        (session, transfer) = (made, pixels)
        VTSessionSetProperty(pixels, key: kVTPixelTransferPropertyKey_ScalingMode, value: kVTScalingMode_Normal)
        let profile =
            settings.codec == .h264 ? kVTProfileLevel_H264_High_AutoLevel : kVTProfileLevel_HEVC_Main_AutoLevel
        let properties: [CFString: Any] = [
            kVTCompressionPropertyKey_RealTime: true,
            kVTCompressionPropertyKey_AllowFrameReordering: false,
            kVTCompressionPropertyKey_ProfileLevel: profile,
            kVTCompressionPropertyKey_AverageBitRate: Int(bitRate),
            kVTCompressionPropertyKey_ExpectedFrameRate: frameRate,
            kVTCompressionPropertyKey_MaxKeyFrameInterval: Int32.max,
        ]
        for (key, value) in properties.merging(ViewColor.encoderProperties, uniquingKeysWith: { $1 }) {
            VTSessionSetProperty(made, key: key, value: value as CFTypeRef)
        }
        VTCompressionSessionPrepareToEncodeFrames(made)
    }

    deinit { invalidate() }

    func setBitRate(_ bitRate: Double) {
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_AverageBitRate, value: Int(bitRate) as CFNumber)
    }

    func invalidate() {
        let isFirst = isInvalidated.withLock { isInvalidated in
            defer { isInvalidated = true }
            return !isInvalidated
        }
        guard isFirst else { return }
        VTCompressionSessionInvalidate(session)
        VTPixelTransferSessionInvalidate(transfer)
    }

    func picture(of canvas: CVPixelBuffer) throws -> CVPixelBuffer {
        guard let pool = VTCompressionSessionGetPixelBufferPool(session) else {
            throw Failure(status: kVTInvalidSessionErr)
        }
        var buffer: CVPixelBuffer?
        let made = CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer)
        guard let buffer else { throw Failure(status: made) }
        // The transfer converts to what the buffer says it holds.
        ViewColor.tag(buffer)
        let status = VTPixelTransferSessionTransferImage(transfer, from: canvas, to: buffer)
        guard status == noErr else { throw Failure(status: status) }
        return buffer
    }

    func encode(
        _ picture: CVPixelBuffer, at seconds: Double, key: Bool, quantizer: Int,
        done: @escaping @Sendable (EncodedPicture?) -> Void
    ) throws {
        var time = CMTime(seconds: seconds, preferredTimescale: 1_000_000)
        if time <= lastTime { time = lastTime + CMTime(value: 1, timescale: 1_000_000) }
        lastTime = time
        var options: [CFString: Any] = [kVTEncodeFrameOptionKey_BaseFrameQP: quantizer]
        if key { options[kVTEncodeFrameOptionKey_ForceKeyFrame] = true }
        let codec = settings.codec
        let status = VTCompressionSessionEncodeFrame(
            session, imageBuffer: picture, presentationTimeStamp: time, duration: .invalid,
            frameProperties: options as CFDictionary, infoFlagsOut: nil
        ) { status, flags, sample in
            guard status == noErr, !flags.contains(.frameDropped), let sample else { return done(nil) }
            done(Self.encoded(sample, codec))
        }
        guard status == noErr else { throw Failure(status: status) }
    }

    private static func encoded(_ sample: CMSampleBuffer, _ codec: VideoCodec) -> EncodedPicture? {
        guard let data = try? sample.dataBuffer?.dataBytes() else { return nil }
        let attachments =
            CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[CFString: Any]]
        let isKey = !(attachments?.first?[kCMSampleAttachmentKey_NotSync] as? Bool ?? false)
        guard isKey else { return EncodedPicture(isKey: false, data: data) }
        let atoms =
            sample.formatDescription.flatMap {
                CMFormatDescriptionGetExtension(
                    $0, extensionKey: kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms)
            } as? [String: Any]
        guard let record = atoms?[codec.atom] as? Data, let name = codec.name(of: record) else { return nil }
        return EncodedPicture(isKey: true, data: data, format: .init(codec: name, record: record))
    }
}

extension VideoCodec {
    // The RFC 6381 name, from the record's own bytes: ISO/IEC 14496-15 5.3.3 for H.264, its annex E for HEVC.
    func name(of record: Data) -> String? {
        let bytes = [UInt8](record)
        switch self {
        case .h264:
            guard bytes.count > 3 else { return nil }
            return "avc1." + bytes[1...3].map(Self.twoDigits).joined()
        case .hevc:
            guard bytes.count > 12 else { return nil }
            let space = ["", "A", "B", "C"][Int(bytes[1] >> 6)]
            let tier = bytes[1] & 0x20 == 0 ? "L" : "H"
            let flags = bytes[2...5].reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
            var constraints = Array(bytes[6...11])
            while constraints.last == 0 { constraints.removeLast() }
            let parts =
                ["hvc1", "\(space)\(bytes[1] & 0x1F)", String(Self.reversed(flags), radix: 16), "\(tier)\(bytes[12])"]
                + constraints.map { String($0, radix: 16, uppercase: true) }
            return parts.joined(separator: ".")
        }
    }

    private static func twoDigits(_ byte: UInt8) -> String {
        (byte < 16 ? "0" : "") + String(byte, radix: 16)
    }

    private static func reversed(_ flags: UInt32) -> UInt32 {
        (0..<32).reduce(0) { made, bit in made | ((flags >> UInt32(bit)) & 1) << UInt32(31 - bit) }
    }
}
