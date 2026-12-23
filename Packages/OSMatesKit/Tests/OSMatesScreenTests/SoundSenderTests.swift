import AVFoundation
import Foundation
import OSMatesExpectations
import OSMatesScreenWire
import OSMatesTesting
import Synchronization
import Testing

@testable import OSMatesScreen

// The machine's samples as Opus by the system's converter.
@Suite(.timeLimit(.minutes(1))) struct SoundSenderTests {
    private final class Packets: Sendable {
        let all = Mutex<[(at: UInt64, data: Data)]>([])
        var count: Int { all.withLock { $0.count } }
        func take(_ at: UInt64, _ data: Data) { all.withLock { $0.append((at, data)) } }
    }

    // The Mac's clock, moved by each block's length.
    private final class Clock: Sendable {
        let seconds = Mutex(1000.0)
        var now: Double { seconds.withLock { $0 } }
        func pass(_ length: Double) { seconds.withLock { $0 += length } }
    }

    private let feed = FakeSoundFeed()
    private let packets = Packets()
    private let clock = Clock()

    private func sender() throws -> SoundSender {
        let now: @Sendable () -> Double = { [clock] in clock.now }
        return try #require(SoundSender(feed, started: 999, now: now, send: packets.take))
    }

    private func play(_ samples: Data) {
        clock.pass(Double(samples.count / 4) / 48_000)
        feed.play(samples)
    }

    // 1 kHz on the left alone.
    static func tone(seconds: Double) -> Data {
        var samples = Data()
        for index in 0..<Int(seconds * 48_000) {
            let value = Int16(sin(Double(index) * 2 * .pi * 1000 / 48_000) * 12_000)
            withUnsafeBytes(of: (value.littleEndian, Int16(0))) { samples.append(contentsOf: $0) }
        }
        return samples
    }

    private static func silence(seconds: Double) -> Data { Data(count: Int(seconds * 48_000) * 4) }

    private static func decoded(_ packets: [Data]) throws -> [(left: Float, right: Float)] {
        var description = AudioStreamBasicDescription(
            mSampleRate: 48_000, mFormatID: kAudioFormatOpus, mFormatFlags: 0, mBytesPerPacket: 0,
            mFramesPerPacket: 960,
            mBytesPerFrame: 0, mChannelsPerFrame: 2, mBitsPerChannel: 0, mReserved: 0)
        let opus = try #require(AVAudioFormat(streamDescription: &description))
        let plain = try #require(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2))
        let converter = try #require(AVAudioConverter(from: opus, to: plain))
        var samples: [(Float, Float)] = []
        for packet in packets {
            let input = AVAudioCompressedBuffer(format: opus, packetCapacity: 1, maximumPacketSize: packet.count)
            packet.withUnsafeBytes { input.data.copyMemory(from: $0.baseAddress!, byteCount: $0.count) }
            input.byteLength = UInt32(packet.count)
            input.packetCount = 1
            input.packetDescriptions?.pointee = AudioStreamPacketDescription(
                mStartOffset: 0, mVariableFramesInPacket: 0, mDataByteSize: UInt32(packet.count))
            let output = try #require(AVAudioPCMBuffer(pcmFormat: plain, frameCapacity: 960))
            nonisolated(unsafe) var given = false
            nonisolated(unsafe) let packetBuffer = input
            var error: NSError?
            converter.convert(to: output, error: &error) { _, status in
                status.pointee = given ? .noDataNow : .haveData
                defer { given = true }
                return given ? nil : packetBuffer
            }
            try #require(error == nil)
            guard let channels = output.floatChannelData else { continue }
            samples += (0..<Int(output.frameLength)).map { (channels[0][$0], channels[1][$0]) }
        }
        return samples
    }

    // The guest's periods are not the packets'.
    @Test func aToneComesOutOfItsPacketsAsItWas() async throws {
        let sender = try sender()
        let tone = Self.tone(seconds: 0.5)
        for start in stride(from: 0, to: tone.count, by: 1764) {
            play(tone[start..<min(start + 1764, tone.count)])
        }
        try await eventually { packets.count == 25 }
        sender.end()

        let made = packets.all.withLock { $0 }
        #expect(made.allSatisfy { $0.data.count <= ScreenWire.maximumSound })
        #expect(zip(made, made.dropFirst()).allSatisfy { $1.at - $0.at == 20_000 })
        #expect(made[0].at == 1_000_000)
        let samples = try Self.decoded(made.map(\.data)).dropFirst(4800)
        #expect(samples.count > 15_000)
        func level(_ channel: ((left: Float, right: Float)) -> Float) -> Float {
            (samples.reduce(0) { $0 + channel($1) * channel($1) } / Float(samples.count)).squareRoot()
        }
        // 12000 of 32768, as a sine's root mean square.
        let (left, right) = (level { $0.left }, level { $0.right })
        #expect(abs(left - 0.259) < 0.03, "\(left)")
        #expect(right < 0.02, "\(right)")
        let rises = zip(samples, samples.dropFirst()).count { $0.left < 0 && $1.left >= 0 }
        #expect(abs(Double(rises) / (Double(samples.count) / 48_000) - 1000) < 20)
    }

    @Test func silenceIsNotSent() async throws {
        let sender = try sender()
        play(Self.silence(seconds: 1))
        play(Self.tone(seconds: 0.1))
        play(Self.silence(seconds: 1))
        try await eventually { packets.count == 10 }
        try await Task.sleep(for: .milliseconds(100))
        #expect(packets.count == 10, "five of the tone, and five for what the encoder holds")
        sender.end()
        #expect(feed.listenerCount == 0)
        play(Self.tone(seconds: 0.1))
        try await Task.sleep(for: .milliseconds(50))
        #expect(packets.count == 10)
    }

    // A guest sends 47 or 49 samples at times, so it stops with part of a packet left.
    @Test func soundAfterAPauseHasTheTimeItWasPlayedAt() async throws {
        let sender = try sender()
        let tone = Self.tone(seconds: 1)
        func play(packets count: Int) {
            for index in 0..<count {
                self.play(tone.prefix((index % 500 == 7 ? 49 : index % 700 == 9 ? 47 : 48) * 4))
            }
        }
        play(packets: 1005)
        try await eventually { packets.count == 50 }
        clock.pass(10)
        let begun = clock.now
        play(packets: 1005)
        try await eventually { packets.count == 100 }

        let times = packets.all.withLock { $0.map(\.at) }
        for (index, at) in times.enumerated() {
            let part = index < 50 ? 1000 : begun
            #expect(abs(Double(at) - (part - 999 + Double(index % 50) * 0.02) * 1e6) <= 1, "packet \(index)")
        }
        sender.end()
    }

    // What a Mac that was busy hands over at once doesn't put the sound ahead of the pictures, or its times back.
    @Test func soundThatComesInABurstStaysInStep() async throws {
        let sender = try sender()
        let packet = Self.tone(seconds: 0.001)
        for _ in 0..<100 { play(packet) }
        clock.pass(0.2)
        for _ in 0..<200 { feed.play(packet) }
        for _ in 0..<400 { play(packet) }
        let end = UInt64((clock.now - 999) * 1e6)
        try await eventually { packets.all.withLock { $0.last?.at ?? 0 } > end - 40_000 }

        let times = packets.all.withLock { $0.map(\.at) }
        #expect(zip(times, times.dropFirst()).allSatisfy { $1 >= $0 + 19_999 }, "\(times)")
        #expect(times.allSatisfy { $0 <= end })
        sender.end()
    }
}
