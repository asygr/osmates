// What `body` gives, or nil once `limit` is over or the caller is cancelled. A body that takes no notice of its
// cancellation goes on, and nobody hears of it.
func within<Value: Sendable>(
    _ limit: Duration, on clock: any Clock<Duration>, _ body: @escaping @Sendable () async -> Value
) async -> Value? {
    let (values, continuation) = AsyncStream.makeStream(of: Optional<Value>.self)
    let work = Task { continuation.yield(await body()) }
    let timer = Task {
        guard (try? await clock.sleep(for: limit)) != nil else { return }
        continuation.yield(nil)
    }
    defer {
        work.cancel()
        timer.cancel()
    }
    for await value in values { return value }
    return nil
}
