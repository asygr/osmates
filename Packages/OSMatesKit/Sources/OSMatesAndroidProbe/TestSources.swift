import Foundation
import OSMatesHypervisor
import Synchronization

// A tone in place of the Mac's microphone, and nothing for its speakers.
enum TestTone {
    static let frequency = 440.0

    static let host = HypervisorEngine.SoundHost(
        startOutput: { _ in
            .init(
                write: { _ in }, buffered: { 0 }, isPaced: false, device: { "nothing" }, latency: { nil },
                underruns: { 0 }, stop: {})
        },
        startInput: { _ in
            let position = Mutex(0)
            return .init(
                available: { 0 },
                read: { buffer in
                    let start = position.withLock { position in
                        defer { position += buffer.count }
                        return position
                    }
                    for index in buffer.indices {
                        let phase = 2 * Double.pi * frequency * Double(start + index) / 48_000
                        buffer[index] = Int16(8000 * sin(phase))
                    }
                    return buffer.count
                }, isPaced: false, device: { "a 440 Hz tone" }, latency: { nil }, stop: {})
        }, microphoneAccess: { .granted }, requestMicrophoneAccess: { $0(true) })
}
