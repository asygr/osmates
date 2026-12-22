import Foundation
import Synchronization

// A read is never cancelled: a cancelled wait would end the stream for good.
final class StreamReader: @unchecked Sendable {
    // Read by one task at a time, which every route's sequence of steps keeps to.
    private var iterator: AsyncStream<Data>.AsyncIterator

    init(_ stream: AsyncStream<Data>) {
        iterator = stream.makeAsyncIterator()
    }

    convenience init(_ channel: any DeviceChannel) {
        self.init(channel.frames)
    }

    // Nil once the connection ended.
    func next() async -> Data? {
        await iterator.next()
    }

    // The read left waiting ends with the connection, which the caller then closes.
    func next(within limit: Duration, on clock: any Clock<Duration> = ContinuousClock()) async -> Data? {
        let reading = Task { await self.next() }
        let waiting = Task { try? await clock.sleep(for: limit) }
        let raced = await withTaskCancellationHandler {
            await race(reading, waiting)
        } onCancel: {
            waiting.cancel()
        }
        switch raced {
        case .first(let frame):
            waiting.cancel()
            return frame
        case .second:
            return nil
        }
    }
}

enum Raced<First: Sendable, Second: Sendable>: Sendable {
    case first(First)
    case second(Second)
}

// Whichever task ends first; neither is cancelled, so the one that loses still gives its value later.
func race<First: Sendable, Second: Sendable>(_ first: Task<First, Never>, _ second: Task<Second, Never>) async
    -> Raced<First, Second>
{
    await withCheckedContinuation { continuation in
        let done = RaceDone()
        Task {
            let value = await first.value
            if done.claim() { continuation.resume(returning: .first(value)) }
        }
        Task {
            let value = await second.value
            if done.claim() { continuation.resume(returning: .second(value)) }
        }
    }
}

private final class RaceDone: Sendable {
    private let claimed = Mutex(false)

    func claim() -> Bool {
        claimed.withLock { claimed in
            defer { claimed = true }
            return !claimed
        }
    }
}
