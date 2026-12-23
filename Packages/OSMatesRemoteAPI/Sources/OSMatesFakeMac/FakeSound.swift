#if !os(watchOS)
    import AVFoundation
    import Foundation

    // Two short notes as Opus packets of 20 ms.
    public enum FakeSound {
        private static let frames: AVAudioFrameCount = 960

        public static let chime: [Data] = packets(count: 30) { time in
            let pitch = time < 0.2 ? 659.26 : 987.77
            let start = time < 0.2 ? 0 : 0.2
            return sin((time - start) * 2 * .pi * pitch) * exp(-(time - start) * 9) * 0.3
        }

        private static func packets(count: Int, _ wave: (Double) -> Double) -> [Data] {
            var opus = AudioStreamBasicDescription(
                mSampleRate: 48_000, mFormatID: kAudioFormatOpus, mFormatFlags: 0, mBytesPerPacket: 0,
                mFramesPerPacket: frames, mBytesPerFrame: 0, mChannelsPerFrame: 2, mBitsPerChannel: 0, mReserved: 0)
            guard let plain = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2),
                let format = AVAudioFormat(streamDescription: &opus),
                let encoder = AVAudioConverter(from: plain, to: format)
            else { return [] }
            encoder.bitRate = 96_000
            return (0..<count).compactMap { index in
                guard let source = AVAudioPCMBuffer(pcmFormat: plain, frameCapacity: frames),
                    let channels = source.floatChannelData
                else { return nil }
                source.frameLength = frames
                for frame in 0..<Int(frames) {
                    let value = Float(wave(Double(index * Int(frames) + frame) / 48_000))
                    channels[0][frame] = value
                    channels[1][frame] = value
                }
                let out = AVAudioCompressedBuffer(format: format, packetCapacity: 1, maximumPacketSize: 1500)
                var next: AVAudioBuffer? = source
                encoder.convert(to: out, error: nil) { _, status in
                    defer { next = nil }
                    status.pointee = next == nil ? .noDataNow : .haveData
                    return next
                }
                guard out.packetCount == 1, let size = out.packetDescriptions?[0].mDataByteSize else { return nil }
                return Data(bytes: out.data, count: Int(size))
            }
        }
    }
#endif
