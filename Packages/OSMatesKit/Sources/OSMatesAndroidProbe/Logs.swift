import Foundation
import OSMatesApplication
import Synchronization

// A file of what one console printed, each line stamped with the seconds since the start, and its lines.
final class LogFile: ConsoleLog, ConsoleLogs, Sendable {
    private struct State {
        var handle: FileHandle?
        var line: [UInt8] = []
    }

    private let state: Mutex<State>
    private let started: ContinuousClock.Instant
    private let lines: @Sendable (String, Duration) -> Void

    init(
        _ url: URL, since started: ContinuousClock.Instant,
        lines: @escaping @Sendable (String, Duration) -> Void = { _, _ in }
    ) throws {
        FileManager.default.createFile(atPath: url.path, contents: nil)
        state = Mutex(State(handle: try FileHandle(forWritingTo: url)))
        self.started = started
        self.lines = lines
    }

    // The engine opens one log, the UART's.
    func open(_ url: URL, lines: @escaping @Sendable (String) -> Void) throws -> any ConsoleLog { self }

    func append(_ bytes: UnsafeRawBufferPointer) {
        let elapsed = ContinuousClock.now - started
        let whole = state.withLock { state -> [String] in
            var whole: [String] = []
            for byte in bytes where byte != 0x0D {
                guard byte == 0x0A || state.line.count >= 4096 else {
                    state.line.append(byte)
                    continue
                }
                whole.append(String(decoding: state.line, as: UTF8.self))
                state.line = []
            }
            let stamp = String(format: "%8.2f ", elapsed / .seconds(1))
            try? state.handle?.write(contentsOf: Data(whole.map { stamp + $0 + "\n" }.joined().utf8))
            return whole
        }
        for line in whole {
            lines(line, elapsed)
        }
    }

    // What the guest wrote without ending the line.
    var partialLine: String { state.withLock { String(decoding: $0.line, as: UTF8.self) } }

    func close(within limit: Duration) {
        state.withLock { state in
            try? state.handle?.write(contentsOf: Data(state.line))
            try? state.handle?.close()
            state.handle = nil
        }
    }
}
