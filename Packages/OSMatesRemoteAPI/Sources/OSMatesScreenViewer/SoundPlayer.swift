import Foundation

public protocol SoundPlaying: Sendable {
    // One Opus packet of 20 ms.
    func play(_ packet: Data)
    func stop()
}

#if !os(watchOS)
    import AVFoundation

    // A short store hides an uneven network. More than that is late sound, which is left out.
    public final class SoundPlayer: SoundPlaying {
        private enum Order: Sendable {
            case play(Data)
            case stop
        }

        private let order: AsyncStream<Order>.Continuation
        private let run: Task<Void, Never>

        public init() {
            let (orders, order) = AsyncStream.makeStream(of: Order.self, bufferingPolicy: .bufferingNewest(16))
            self.order = order
            run = Task {
                let output = SoundOutput()
                for await order in orders {
                    switch order {
                    case .play(let packet): await output.play(packet)
                    case .stop: await output.stop()
                    }
                }
            }
        }

        deinit { order.finish() }

        public func play(_ packet: Data) { order.yield(.play(packet)) }
        public func stop() { order.yield(.stop) }
    }

    private actor SoundOutput {
        // 60 ms before it starts, 200 ms at most.
        private static let packetsToStart = 3
        private static let mostPackets = 10

        private let engine = AVAudioEngine()
        private let player = AVAudioPlayerNode()
        private var decoder = SoundDecoder()
        private var queued = 0

        init() {
            engine.attach(player)
            engine.connect(player, to: engine.mainMixerNode, format: SoundDecoder.format)
        }

        func play(_ packet: Data) {
            guard queued < Self.mostPackets, isReady(), let samples = decoder.samples(of: packet) else { return }
            queued += 1
            player.scheduleBuffer(samples, completionCallbackType: .dataPlayedBack) { [weak self] _ in
                Task { await self?.played() }
            }
            if queued >= Self.packetsToStart, !player.isPlaying { player.play() }
        }

        func stop() {
            player.stop()
            engine.stop()
            decoder = SoundDecoder()
            #if os(iOS)
                try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
            #endif
        }

        // Run dry, it gathers a few packets again.
        private func played() {
            queued -= 1
            if queued == 0, player.isPlaying { player.pause() }
        }

        // The system stops the engine when the output changes, and it starts again here with the next packet.
        private func isReady() -> Bool {
            guard !engine.isRunning else { return true }
            #if os(iOS)
                // Quiet with the switch, and beside other sound: the person didn't start a film.
                try? AVAudioSession.sharedInstance().setCategory(.ambient)
                try? AVAudioSession.sharedInstance().setActive(true)
            #endif
            player.stop()
            engine.prepare()
            return (try? engine.start()) != nil
        }
    }

    struct SoundDecoder {
        static let packetFrames: AVAudioFrameCount = 960
        static let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2)

        private var converter: AVAudioConverter?

        mutating func samples(of packet: Data) -> AVAudioPCMBuffer? {
            var opus = AudioStreamBasicDescription(
                mSampleRate: 48_000, mFormatID: kAudioFormatOpus, mFormatFlags: 0, mBytesPerPacket: 0,
                mFramesPerPacket: Self.packetFrames, mBytesPerFrame: 0, mChannelsPerFrame: 2, mBitsPerChannel: 0,
                mReserved: 0)
            guard let format = Self.format, let source = AVAudioFormat(streamDescription: &opus) else { return nil }
            if converter == nil { converter = AVAudioConverter(from: source, to: format) }
            let compressed = AVAudioCompressedBuffer(
                format: source, packetCapacity: 1, maximumPacketSize: max(packet.count, 1))
            packet.withUnsafeBytes { bytes in
                if let start = bytes.baseAddress { compressed.data.copyMemory(from: start, byteCount: bytes.count) }
            }
            compressed.byteLength = UInt32(packet.count)
            compressed.packetCount = 1
            compressed.packetDescriptions?[0] = AudioStreamPacketDescription(
                mStartOffset: 0, mVariableFramesInPacket: 0, mDataByteSize: UInt32(packet.count))
            guard let converter, let out = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: Self.packetFrames * 2)
            else {
                return nil
            }
            var next: AVAudioBuffer? = compressed
            var error: NSError?
            converter.convert(to: out, error: &error) { _, status in
                defer { next = nil }
                status.pointee = next == nil ? .noDataNow : .haveData
                return next
            }
            return error == nil && out.frameLength > 0 ? out : nil
        }
    }
#endif
