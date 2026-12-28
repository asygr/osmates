import Foundation
import OSMatesDomain

// A limit on the guest's clock. A machine waiting for disk space holds its guest for minutes (ADR-0046), and a request
// in flight waits; the Mac's sleep and a hold for it stand the limit still too (ADR-0109).
public struct GuestDeadline: Sendable {
    public let clock: any Clock<Duration>
    private let frozenTime: @Sendable () -> Duration

    public init(
        clock: any Clock<Duration> = SuspendingClock(), frozenTime: @escaping @Sendable () -> Duration = { .zero }
    ) {
        self.clock = clock
        self.frozenTime = frozenTime
    }

    // Returns once `limit` of the clock passed with the guest running.
    public func waitOut(_ limit: Duration) async throws {
        try await Self.wait(limit, on: self.clock, frozenTime: frozenTime)
    }

    private static func wait<C: Clock>(
        _ limit: Duration, on clock: C, frozenTime: @Sendable () -> Duration
    ) async throws where C.Duration == Duration {
        let start = clock.now
        let frozen = frozenTime()
        var lastFrozen = frozen
        var remaining = limit
        repeat {
            try await clock.sleep(for: remaining)
            let nowFrozen = frozenTime()
            remaining = limit - (start.duration(to: clock.now) - (nowFrozen - frozen))
            // It stands still with the guest, so the next look waits a while.
            if nowFrozen > lastFrozen {
                remaining = max(remaining, min(limit, .seconds(1)))
            }
            lastFrozen = nowFrozen
        } while remaining > .zero
    }

    // `body` stops at a cancel, which the limit gives it too.
    public func within<Value: Sendable>(
        _ limit: Duration, orThrow failure: ServiceError, _ body: @escaping @Sendable () async throws -> Value
    ) async throws -> Value {
        try await withThrowingTaskGroup(of: Value.self) { group in
            group.addTask(operation: body)
            group.addTask {
                try await waitOut(limit)
                throw failure
            }
            defer { group.cancelAll() }
            guard let value = try await group.next() else { throw CancellationError() }
            return value
        }
    }
}
