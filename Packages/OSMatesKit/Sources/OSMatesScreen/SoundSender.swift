import AVFoundation
import Dispatch
import Foundation
import OSMatesApplication
import OSMatesScreenWire

// What the machine plays, as Opus by the system's converter: 48 kHz stereo, 20 ms a packet. Silence isn't sent.
//
// @unchecked: everything below `queue` is read and written on it alone.
final class SoundSender: @unchecked Sendable {
    typealias Send = @Sendable (_ microseconds: UInt64, _ packet: Data) -> Void

    static let samples = 960
    static let bitRate = 96_000
    private static let rate = 48_000.0
    private static let bytesPerFrame = 4
    // Silent packets that still go, so what the encoder holds of the sound before comes out.
    private static let tail = 5
    // The machine's sound comes in periods of its own. Farther behind the packets' own clock than this, it paused.
    private static let drift = 0.06

    private let id = UUID()
    private let feed: any MachineSoundFeed
    private let started: Double
    private let now: @Sendable () -> Double
    private let send: Send
    private let queue = DispatchQueue(label: "com.osmates.screen-sound", qos: .userInteractive)
    private let converter: AVAudioConverter
    private let plain: AVAudioFormat
    private let opus: AVAudioFormat
    private var waiting = Data()
    // When the first sample that waits was played.
    private var next = 0.0
    // More sound came than time went by, as from a guest whose clock runs fast. It is left out until time has caught up,
    // so the packets' times never go back.
    private var isAhead = false
    private var silent = 0

    init?(
        _ feed: any MachineSoundFeed, started: Double, now: @escaping @Sendable () -> Double = { ScreenClock.seconds },
        send: @escaping Send
    ) {
        var description = AudioStreamBasicDescription(
            mSampleRate: Self.rate, mFormatID: kAudioFormatOpus, mFormatFlags: 0, mBytesPerPacket: 0,
            mFramesPerPacket: UInt32(Self.samples), mBytesPerFrame: 0, mChannelsPerFrame: 2, mBitsPerChannel: 0,
            mReserved: 0)
        guard
            let plain = AVAudioFormat(
                commonFormat: .pcmFormatInt16, sampleRate: Self.rate, channels: 2, interleaved: true),
            let opus = AVAudioFormat(streamDescription: &description),
            let converter = AVAudioConverter(from: plain, to: opus)
        else { return nil }
        converter.bitRate = Self.bitRate
        (self.plain, self.opus, self.converter) = (plain, opus, converter)
        (self.feed, self.started, self.now, self.send) = (feed, started, now, send)
        silent = Self.tail
        feed.listen(id) { [weak self] samples in
            guard let self else { return }
            let at = now()
            queue.async { self.take(samples, at: at) }
        }
    }

    func end() { feed.leave(id) }

    deinit { feed.leave(id) }

    private func take(_ samples: Data, at now: Double) {
        let begun = now - Self.length(of: samples)
        let late = begun - (next + Self.length(of: waiting))
        if late > Self.drift { (waiting, next) = (Data(), begun) }
        isAhead = late < (isAhead ? 0 : -Self.drift)
        guard !isAhead else { return }
        waiting.append(samples)
        let size = Self.samples * Self.bytesPerFrame
        while waiting.count >= size {
            packet(waiting.prefix(size))
            waiting = Data(waiting.dropFirst(size))
            next += Double(Self.samples) / Self.rate
        }
    }

    private static func length(of samples: Data) -> Double { Double(samples.count / bytesPerFrame) / rate }

    private func packet(_ samples: Data) {
        silent = samples.contains { $0 != 0 } ? 0 : silent + 1
        guard silent <= Self.tail, let packet = encoded(samples), packet.count <= ScreenWire.maximumSound else {
            return
        }
        send(UInt64((max(0, next - started) * 1e6).rounded()), packet)
    }

    private func encoded(_ samples: Data) -> Data? {
        let frames = AVAudioFrameCount(Self.samples)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: plain, frameCapacity: frames),
            let to = buffer.int16ChannelData?[0]
        else { return nil }
        buffer.frameLength = frames
        samples.withUnsafeBytes { from in
            UnsafeMutableRawBufferPointer(start: to, count: from.count).copyMemory(from: from)
        }
        let out = AVAudioCompressedBuffer(
            format: opus, packetCapacity: 1, maximumPacketSize: converter.maximumOutputPacketSize)
        nonisolated(unsafe) var given = false
        nonisolated(unsafe) let input = buffer
        var error: NSError?
        converter.convert(to: out, error: &error) { _, status in
            status.pointee = given ? .noDataNow : .haveData
            defer { given = true }
            return given ? nil : input
        }
        guard error == nil, out.packetCount == 1, let description = out.packetDescriptions?.pointee else { return nil }
        return Data(bytes: out.data, count: Int(description.mDataByteSize))
    }
}
