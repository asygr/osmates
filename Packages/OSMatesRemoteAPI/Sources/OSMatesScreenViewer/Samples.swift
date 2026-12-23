#if !os(watchOS)
    import CoreMedia
    import CoreVideo
    import Foundation
    import OSMatesScreenWire

    enum Samples {
        static func format(of configuration: VideoConfiguration) -> CMVideoFormatDescription? {
            guard let codec = VideoCodec(name: configuration.codec) else { return nil }
            let extensions =
                [
                    kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms: [codec.atom: configuration.record],
                    kCMFormatDescriptionExtension_ColorPrimaries: kCMFormatDescriptionColorPrimaries_ITU_R_709_2,
                    // VideoToolbox writes BT.709 into the stream even when told sRGB, so the format says it.
                    kCMFormatDescriptionExtension_TransferFunction: kCMFormatDescriptionTransferFunction_sRGB,
                    kCMFormatDescriptionExtension_YCbCrMatrix: kCMFormatDescriptionYCbCrMatrix_ITU_R_709_2,
                ] as CFDictionary
            var made: CMVideoFormatDescription?
            CMVideoFormatDescriptionCreate(
                allocator: nil, codecType: codec.type, width: Int32(configuration.width),
                height: Int32(configuration.height), extensions: extensions, formatDescriptionOut: &made)
            return made
        }

        static func sample(of frame: VideoFrame, format: CMVideoFormatDescription) -> CMSampleBuffer? {
            let timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: .zero, decodeTimeStamp: .invalid)
            guard let block = try? CMBlockBuffer(length: frame.data.count, flags: .assureMemoryNow),
                (try? frame.data.withUnsafeBytes { try block.replaceDataBytes(with: $0) }) != nil,
                let sample = try? CMSampleBuffer(
                    dataBuffer: block, formatDescription: format, numSamples: 1, sampleTimings: [timing],
                    sampleSizes: [frame.data.count])
            else { return nil }
            sample.sampleAttachments[0][.displayImmediately] = true
            if !frame.isKey { sample.sampleAttachments[0][.notSync] = true }
            return sample
        }
    }
#endif
