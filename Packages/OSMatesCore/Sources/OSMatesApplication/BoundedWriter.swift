import Foundation
import Synchronization

// Writes without waiting and keeps what the socket didn't take, refusing past `bound` bytes kept.
public final class BoundedWriter: Sendable {
    private let channel: any ViewChannel
    private let bound: Int
    private let state = Mutex((pending: Data(), waits: false, failed: false))

    public init(channel: any ViewChannel, bound: Int) {
        self.channel = channel
        self.bound = bound
    }

    public func put(_ bytes: Data) -> Bool {
        let fits = state.withLock { state -> Bool in
            guard !state.failed, state.pending.count + bytes.count <= bound else { return false }
            state.pending.append(bytes)
            return true
        }
        guard fits else { return false }
        flush()
        return !state.withLock { $0.failed }
    }

    // Returns once no more than `bytes` wait, or the other end went.
    public func waits(for bytes: Int) async {
        while state.withLock({ !$0.failed && $0.pending.count > bytes }), !channel.isClosed {
            await withCheckedContinuation { continuation in channel.whenWritable { continuation.resume() } }
        }
    }

    private func flush() {
        state.withLock { state in
            guard !state.waits, !state.failed, !state.pending.isEmpty else { return }
            guard let written = channel.write(state.pending) else {
                state.failed = true
                return
            }
            state.pending = Data(state.pending.dropFirst(written))
            guard !state.pending.isEmpty else { return }
            state.waits = true
            channel.whenWritable { [weak self] in
                self?.state.withLock { $0.waits = false }
                self?.flush()
            }
        }
    }
}

extension ViewChannel {
    // Every byte, waiting for room as it needs; false once the other end went.
    public func writeAll(_ bytes: Data) async -> Bool {
        var offset = 0
        while offset < bytes.count {
            guard let written = write(bytes.dropFirst(offset)) else { return false }
            offset += written
            if offset < bytes.count {
                await withCheckedContinuation { continuation in whenWritable { continuation.resume() } }
            }
        }
        return true
    }
}
