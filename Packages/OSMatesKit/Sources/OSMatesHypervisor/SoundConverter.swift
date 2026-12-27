import AVFAudio

// 16-bit frames of one rate and channel count into another's, a stretch of a stream at a time, by Apple's converter
// (ADR-0295). One thread converts at a time.
final class SoundConverter {
    struct Format: Equatable {
        var rate: Int
        var channels: Int
    }

    // Frames one call takes at most.
    static let capacity = 4096

    private let source: Format
    private let target: Format
    // Nil between equal rates, whose channels alone change.
    private let converter: AVAudioConverter?
    private let input: AVAudioPCMBuffer?
    private let output: AVAudioPCMBuffer?

    init?(from source: Format, to target: Format) {
        self.source = source
        self.target = target
        guard source.rate != target.rate else {
            (converter, input, output) = (nil, nil, nil)
            return
        }
        let format = { (rate: Int) in
            AVAudioFormat(
                commonFormat: .pcmFormatInt16, sampleRate: Double(rate), channels: AVAudioChannelCount(target.channels),
                interleaved: true)
        }
        let room = Self.capacity * target.rate / source.rate + 64
        guard let from = format(source.rate), let to = format(target.rate),
            let converter = AVAudioConverter(from: from, to: to),
            let input = AVAudioPCMBuffer(pcmFormat: from, frameCapacity: AVAudioFrameCount(Self.capacity)),
            let output = AVAudioPCMBuffer(pcmFormat: to, frameCapacity: AVAudioFrameCount(room))
        else { return nil }
        // Without the trailing frames a stream has yet to send.
        converter.primeMethod = .none
        (self.converter, self.input, self.output) = (converter, input, output)
    }

    // Interleaved samples, at most `capacity` frames; the converter keeps a few back for the next call.
    func convert(_ samples: [Int16]) -> [Int16] {
        let mixed = Self.mix(samples, from: source.channels, to: target.channels)
        guard let converter, let input, let output else { return mixed }
        let frames = min(mixed.count / target.channels, Self.capacity)
        guard frames > 0, let place = input.int16ChannelData?[0] else { return [] }
        for index in 0..<frames * target.channels {
            place[index] = mixed[index]
        }
        input.frameLength = AVAudioFrameCount(frames)
        let given = Given()
        var error: NSError?
        let status = converter.convert(to: output, error: &error) { _, outcome in
            guard !given.isTaken else {
                outcome.pointee = .noDataNow
                return nil
            }
            given.isTaken = true
            outcome.pointee = .haveData
            return input
        }
        guard status != .error, let converted = output.int16ChannelData?[0] else { return [] }
        return Array(UnsafeBufferPointer(start: converted, count: Int(output.frameLength) * target.channels))
    }

    private final class Given {
        var isTaken = false
    }

    // One channel goes to both, and both come to their mean.
    static func mix(_ samples: [Int16], from: Int, to: Int) -> [Int16] {
        switch (from, to) {
        case (1, 2): samples.flatMap { [$0, $0] }
        case (2, 1):
            stride(from: 0, to: samples.count - 1, by: 2).map {
                Int16((Int(samples[$0]) + Int(samples[$0 + 1])) / 2)
            }
        default: samples
        }
    }
}
