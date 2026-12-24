// Waits for something another task does. False once `timeout` is over or the test is cancelled.
public func eventually(
    timeout: Duration = .seconds(10), isolation: isolated (any Actor)? = #isolation, _ isTrue: () async -> Bool
) async throws -> Bool {
    let end = ContinuousClock.now + timeout
    while await !isTrue() {
        guard ContinuousClock.now < end else { return false }
        try await Task.sleep(for: .milliseconds(5))
    }
    return true
}
