#if !os(watchOS)
    import CoreGraphics
    import CoreMedia
    import CoreVideo
    import Foundation
    import Synchronization
    import VideoToolbox

    // H.264 as the Mac sends it: one frame in, one out.
    final class FakeEncoder {
        struct Frame: Sendable {
            var isKey: Bool
            var data: Data
            var codec: String
            // With a key frame.
            var record: Data?
        }

        let width: Int
        let height: Int
        private let session: VTCompressionSession
        private let pool: CVPixelBufferPool
        private var count: Int64 = 0

        init?(width: Int, height: Int) {
            let buffers =
                [
                    kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA,
                    kCVPixelBufferWidthKey: width, kCVPixelBufferHeightKey: height,
                    kCVPixelBufferIOSurfacePropertiesKey: [CFString: Any](),
                ] as [CFString: Any]
            var session: VTCompressionSession?
            var pool: CVPixelBufferPool?
            VTCompressionSessionCreate(
                allocator: nil, width: Int32(width), height: Int32(height), codecType: kCMVideoCodecType_H264,
                encoderSpecification: nil, imageBufferAttributes: nil, compressedDataAllocator: nil,
                outputCallback: nil, refcon: nil, compressionSessionOut: &session)
            CVPixelBufferPoolCreate(nil, nil, buffers as CFDictionary, &pool)
            guard let session, let pool else { return nil }
            (self.width, self.height, self.session, self.pool) = (width, height, session, pool)
            let properties: [CFString: Any] = [
                kVTCompressionPropertyKey_RealTime: true,
                kVTCompressionPropertyKey_AllowFrameReordering: false,
                kVTCompressionPropertyKey_ProfileLevel: kVTProfileLevel_H264_High_AutoLevel,
                kVTCompressionPropertyKey_AverageBitRate: 12_000_000,
                kVTCompressionPropertyKey_MaxKeyFrameInterval: Int32.max,
                kVTCompressionPropertyKey_ColorPrimaries: kCVImageBufferColorPrimaries_ITU_R_709_2,
                kVTCompressionPropertyKey_TransferFunction: kCVImageBufferTransferFunction_sRGB,
                kVTCompressionPropertyKey_YCbCrMatrix: kCVImageBufferYCbCrMatrix_ITU_R_709_2,
            ]
            VTSessionSetProperties(session, propertyDictionary: properties as CFDictionary)
        }

        deinit { VTCompressionSessionInvalidate(session) }

        func encode(isKey: Bool, _ paint: (CGContext) -> Void) -> Frame? {
            var made: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, pool, &made)
            guard let buffer = made else { return nil }
            CVPixelBufferLockBaseAddress(buffer, [])
            let info = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
            let context = CGColorSpace(name: CGColorSpace.sRGB).flatMap {
                CGContext(
                    data: CVPixelBufferGetBaseAddress(buffer), width: width, height: height, bitsPerComponent: 8,
                    bytesPerRow: CVPixelBufferGetBytesPerRow(buffer), space: $0, bitmapInfo: info)
            }
            if let context { paint(context) }
            CVPixelBufferUnlockBaseAddress(buffer, [])
            CVBufferSetAttachments(
                buffer,
                [
                    kCVImageBufferColorPrimariesKey: kCVImageBufferColorPrimaries_ITU_R_709_2,
                    kCVImageBufferTransferFunctionKey: kCVImageBufferTransferFunction_sRGB,
                    kCVImageBufferYCbCrMatrixKey: kCVImageBufferYCbCrMatrix_ITU_R_709_2,
                ] as CFDictionary, .shouldPropagate)
            count += 1
            let frame = Mutex<Frame?>(nil)
            let options = isKey ? [kVTEncodeFrameOptionKey_ForceKeyFrame: true] as CFDictionary : nil
            VTCompressionSessionEncodeFrame(
                session, imageBuffer: buffer, presentationTimeStamp: CMTime(value: count, timescale: 60),
                duration: .invalid, frameProperties: options, infoFlagsOut: nil
            ) { status, _, sample in
                guard status == noErr, let sample else { return }
                let made = Self.frame(of: sample)
                frame.withLock { $0 = made }
            }
            // Returns once the block above ran.
            VTCompressionSessionCompleteFrames(session, untilPresentationTimeStamp: .invalid)
            return frame.withLock { $0 }
        }

        private static func frame(of sample: CMSampleBuffer) -> Frame? {
            guard let data = try? sample.dataBuffer?.dataBytes() else { return nil }
            let isKey = sample.sampleAttachments.first?[.notSync] as? Bool != true
            guard isKey else { return Frame(isKey: false, data: data, codec: "") }
            let atoms = sample.formatDescription?.extensions[.sampleDescriptionExtensionAtoms]?
                .propertyListRepresentation
            guard let record = (atoms as? [String: Any])?["avcC"] as? Data, record.count > 3 else { return nil }
            let bytes = [UInt8](record)
            return Frame(
                isKey: true, data: data, codec: String(format: "avc1.%02x%02x%02x", bytes[1], bytes[2], bytes[3]),
                record: record)
        }
    }
#endif
