import Synchronization

// At most `perSecond` in any second; the rest are refused until the second has passed.
final class RateLimit: Sendable {
    private let perSecond: Int
    private let clock: @Sendable () -> ContinuousClock.Instant
    private let state = Mutex<(start: ContinuousClock.Instant?, count: Int)>((nil, 0))

    init(perSecond: Int, clock: @escaping @Sendable () -> ContinuousClock.Instant) {
        self.perSecond = perSecond
        self.clock = clock
    }

    func admit() -> Bool {
        let now = clock()
        return state.withLock { state in
            if let start = state.start, now - start < .seconds(1) {
                guard state.count < perSecond else { return false }
                state.count += 1
                return true
            }
            state = (now, 1)
            return true
        }
    }
}
