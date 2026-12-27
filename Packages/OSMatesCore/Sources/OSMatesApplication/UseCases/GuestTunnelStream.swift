import Foundation
import OSMatesDomain
import Synchronization

// A connection the guest agent took in the guest, as the host's end of it (ADR-0084, ADR-0293).
final class GuestTunnelStream: HostStream {
    private struct State {
        var readOffset: UInt64 = 0
        var writeOffset: UInt64 = 0
        var room = GuestTunnelLimits.maximumQueued
        var isClosed = false
        var reads: [UUID: Task<GuestTunnelChunk, any Error>] = [:]
    }

    let peer = HostPeer.local
    private let tunnel: String
    private let calls: TunnelCalls
    private let state = Mutex(State())

    init(_ tunnel: String, calls: TunnelCalls) {
        self.tunnel = tunnel
        self.calls = calls
    }

    // One read at a time, and no more than the agent gives in one answer.
    func read(upTo count: Int) async throws -> Data? {
        while true {
            let offset = state.withLock { $0.readOffset }
            let chunk = try await chunk(at: offset)
            if !chunk.data.isEmpty {
                state.withLock { $0.readOffset += UInt64(chunk.data.count) }
                return chunk.data
            }
            switch chunk.end {
            case nil: continue
            case .eof?: return nil
            case .reset?, .refused?, .failed?: throw POSIXError(.ECONNRESET)
            }
        }
    }

    // A close ends the read under way.
    private func chunk(at offset: UInt64) async throws -> GuestTunnelChunk {
        let id = UUID()
        let read = Task { [calls, tunnel] in try await calls.read(tunnel, .tcp, at: offset, room: false) }
        let isClosed = state.withLock { state in
            state.reads[id] = read
            return state.isClosed
        }
        defer { state.withLock { $0.reads[id] = nil } }
        if isClosed { read.cancel() }
        return try await withTaskCancellationHandler {
            try await read.value
        } onCancel: {
            read.cancel()
        }
    }

    func write(_ data: Data) async throws {
        var pending = data
        var pause = Duration.milliseconds(5)
        while !pending.isEmpty {
            let (offset, room, isClosed) = state.withLock { ($0.writeOffset, $0.room, $0.isClosed) }
            guard !isClosed else { throw POSIXError(.ECONNRESET) }
            let sent = try await calls.send(Data(pending.prefix(room)), at: offset, closing: false, to: tunnel)
            let count = min(Int(sent.taken - offset), pending.count)
            pending.removeFirst(count)
            state.withLock {
                $0.writeOffset = sent.taken
                $0.room = sent.room
            }
            guard count == 0, !pending.isEmpty else { continue }
            try await calls.timing.clock.sleep(for: pause)
            pause = min(pause * 2, calls.timing.roomPoll)
        }
    }

    func finishWriting() async {
        let offset = state.withLock { $0.writeOffset }
        _ = try? await calls.send(Data(), at: offset, closing: true, to: tunnel)
    }

    func close(reset: Bool) {
        let reads: [Task<GuestTunnelChunk, any Error>] = state.withLock { state in
            guard !state.isClosed else { return [] }
            state.isClosed = true
            calls.close(tunnel, reset: reset)
            return Array(state.reads.values)
        }
        for read in reads { read.cancel() }
    }
}
