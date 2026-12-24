import Foundation
import OSMatesApplication
import OSMatesDomain
import OSMatesScreenWire
import Synchronization

// What goes to the process with the WebSocket, in order. The socket never makes the worker wait, so what it doesn't
// take yet waits here, within a limit.
final class LinkWriter: Sendable {
    // A message at the largest and some small ones.
    static let limit = ScreenWire.largestToViewer + (1 << 20)
    // More than this waiting is a path that sound would only come late on.
    static let soundLimit = 32 << 10
    static let closeLimit = DispatchTimeInterval.seconds(2)

    private struct State {
        var waiting: [Data] = []
        // Of the first that waits, already written.
        var written = 0
        var bytes = 0
        var waitsForRoom = false
        var ends = false
    }

    private static let timers = DispatchQueue(label: "com.osmates.screen-close", qos: .userInitiated)

    private let channel: any ViewChannel
    private let state = Mutex(State())

    init(_ channel: any ViewChannel) { self.channel = channel }

    // False once more waits than a viewer who reads would leave.
    func send(_ message: ScreenLink) -> Bool {
        let data = message.encoded
        return state.withLock { state in
            guard !state.ends else { return true }
            guard state.bytes + data.count <= Self.limit else { return false }
            state.waiting.append(data)
            state.bytes += data.count
            write(&state)
            return true
        }
    }

    var isBehind: Bool { state.withLock { $0.bytes > Self.soundLimit } }

    // What hasn't begun to go out stays behind.
    func end(_ code: ScreenClose) {
        state.withLock { state in
            guard !state.ends else { return }
            state.ends = true
            let begun = state.written > 0 ? state.waiting.prefix(1) : []
            state.waiting = begun + [ScreenLink.end(code.rawValue).encoded]
            state.bytes = state.waiting.reduce(0) { $0 + $1.count } - state.written
            write(&state)
        }
        // It holds the writer, which the session lets go of now, until the code is out.
        Self.timers.asyncAfter(deadline: .now() + Self.closeLimit) { [self] in channel.close() }
    }

    private func write(_ state: inout State) {
        guard !state.waitsForRoom else { return }
        while let first = state.waiting.first {
            guard let count = channel.write(state.written == 0 ? first : first.dropFirst(state.written)) else {
                (state.waiting, state.bytes, state.written) = ([], 0, 0)
                return
            }
            state.bytes -= count
            state.written += count
            guard state.written == first.count else {
                state.waitsForRoom = true
                channel.whenWritable { [weak self] in self?.roomCame() }
                return
            }
            state.waiting.removeFirst()
            state.written = 0
        }
        if state.ends { channel.close() }
    }

    private func roomCame() {
        state.withLock { state in
            state.waitsForRoom = false
            write(&state)
        }
    }
}
