import Foundation
import OSMatesApplication
import OSMatesDomain

// A connection to the guest's localhost over adbd's tcp service. adb has no half close: after the Mac's end the stream
// stays open for the guest's reply, until the guest closes it or nothing came for `idle`.
final class AndroidTunnel: Sendable {
    private struct State: Sendable {
        var received = ByteWindow()
        var sending = ByteWindow()
        var sendingEnds = false
        var end: GuestTunnelEnd?
        var failure: ServiceError?

        var room: Int { GuestTunnelLimits.maximumQueued - sending.count }
    }

    private let state: Watched<State>
    private let clock: any Clock<Duration>
    private let work: Task<Void, Never>

    init(_ stream: ADBStream, clock: any Clock<Duration>, idle: Duration = GuestTunnelLimits.idle) {
        let state = Watched(State())
        self.state = state
        self.clock = clock
        work = Task {
            await withTaskGroup(of: Void.self) { group in
                group.addTask { await Self.receive(from: stream, into: state) }
                group.addTask { await Self.send(to: stream, from: state, idle: idle, clock: clock) }
            }
        }
    }

    deinit {
        work.cancel()
    }

    private static func receive(from stream: ADBStream, into state: Watched<State>) async {
        do {
            while let data = try await stream.read(upTo: ADBPacketReader.maximumPayload) {
                state.update { $0.received.append(data) }
                try await state.wait { $0.received.count < GuestTunnelLimits.maximumQueued ? () : nil }
            }
            state.update { $0.end = $0.end ?? .eof }
        } catch {
            stream.close()
            state.update { state in
                state.failure = error as? ServiceError
                state.end = state.end ?? .reset
            }
        }
    }

    private static func send(
        to stream: ADBStream, from state: Watched<State>, idle: Duration, clock: any Clock<Duration>
    ) async {
        do {
            while true {
                let data = try await state.wait { state -> Data? in
                    guard state.end == nil else { throw ADBStreamError.closed }
                    guard state.sending.count > 0 || state.sendingEnds else { return nil }
                    return state.sending.takeFirst(stream.largestWrite)
                }
                guard !data.isEmpty else { break }
                try await stream.write(data)
            }
            var last = state.read(\.received.end)
            while let end = try await state.wait(
                upTo: idle, on: clock,
                for: { state -> UInt64? in
                    guard state.end == nil else { throw ADBStreamError.closed }
                    return state.received.end == last ? nil : state.received.end
                })
            {
                last = end
            }
            stream.close()
        } catch {
            // The guest's side ended or the tunnel was closed, which `receive` reports.
        }
    }

    func send(_ data: Data, at offset: UInt64, closing: Bool) throws -> GuestTunnelTaken {
        let (end, overflow) = offset.addingReportingOverflow(UInt64(data.count))
        guard !overflow else { throw GuestRequestError.invalidOffset(offset) }
        return try state.update { state -> Result<GuestTunnelTaken, any Error> in
            if let failure = state.failure { return .failure(failure) }
            if state.sending.end < end {
                guard state.end == nil, !state.sendingEnds else { return .failure(ServiceError.guestInputClosed) }
            }
            guard state.sending.accept(data, at: offset, room: GuestTunnelLimits.maximumQueued) else {
                return .failure(GuestRequestError.invalidOffset(offset))
            }
            if closing, state.sending.end >= end { state.sendingEnds = true }
            return .success(GuestTunnelTaken(taken: min(state.sending.end, end), room: state.room))
        }.get()
    }

    func read(at offset: UInt64, length: Int, waiting wait: Duration, room: Bool) async throws -> GuestTunnelChunk {
        let chunk = { (state: State) in
            let isLast = state.received.count <= length
            return GuestTunnelChunk(
                data: Data(state.received.bytes.prefix(length)), offset: offset, taken: state.sending.end,
                room: state.room, end: isLast ? state.end : nil)
        }
        return try await state.wait(upTo: wait, on: clock) { state -> GuestTunnelChunk? in
            guard state.received.drop(before: offset) else { throw GuestRequestError.invalidOffset(offset) }
            if let failure = state.failure, state.received.count == 0 { throw failure }
            guard state.received.count > 0 || state.end != nil || (room && state.room >= GuestTunnelLimits.roomMark)
            else { return nil }
            return chunk(state)
        } ?? state.read(chunk)
    }

    func close() {
        work.cancel()
    }
}
