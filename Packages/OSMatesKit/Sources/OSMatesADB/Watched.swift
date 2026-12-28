import Synchronization

// A value that callers wait on until it holds what they need. Every change wakes them to look again.
final class Watched<Value: Sendable>: Sendable {
    private struct Guarded {
        var value: Value
        var waiters: [UInt64: CheckedContinuation<Void, Never>] = [:]
        var expired: Set<UInt64> = []
        var nextWaiter: UInt64 = 0

        mutating func wakeAll() -> [CheckedContinuation<Void, Never>] {
            defer { waiters = [:] }
            return Array(waiters.values)
        }
    }

    private let guarded: Mutex<Guarded>

    init(_ value: Value) {
        guarded = Mutex(Guarded(value: value))
    }

    func read<Result: Sendable>(_ body: (Value) -> Result) -> Result {
        guarded.withLock { body($0.value) }
    }

    @discardableResult
    func update<Result: Sendable>(_ body: (inout Value) -> Result) -> Result {
        let (result, waiters) = guarded.withLock { guarded in
            let result = body(&guarded.value)
            return (result, guarded.wakeAll())
        }
        for waiter in waiters { waiter.resume() }
        return result
    }

    // What `body` first answers with, which it may take out of the value; nil once `limit` passed without.
    func wait<Found: Sendable>(
        upTo limit: Duration, on clock: any Clock<Duration>, for body: (inout Value) throws -> Found?
    ) async throws -> Found? {
        let id = newWaiter()
        let timer = Task {
            try await clock.sleep(for: limit)
            guarded.withLock { guarded -> CheckedContinuation<Void, Never>? in
                guarded.expired.insert(id)
                return guarded.waiters.removeValue(forKey: id)
            }?.resume()
        }
        defer {
            timer.cancel()
            _ = guarded.withLock { $0.expired.remove(id) }
        }
        return try await look(as: id, for: body)
    }

    func wait<Found: Sendable>(for body: (inout Value) throws -> Found?) async throws -> Found {
        // Without a limit the look ends with an answer or a throw.
        guard let found = try await look(as: newWaiter(), for: body) else { throw CancellationError() }
        return found
    }

    private func newWaiter() -> UInt64 {
        guarded.withLock { guarded in
            guarded.nextWaiter += 1
            return guarded.nextWaiter
        }
    }

    private enum Look<Found: Sendable>: Sendable {
        case found(Found)
        case failed(any Error)
        case expired
        case again
    }

    private func look<Found: Sendable>(as id: UInt64, for body: (inout Value) throws -> Found?) async throws
        -> Found?
    {
        while true {
            var look = Look<Found>.again
            await withTaskCancellationHandler {
                await withCheckedContinuation { continuation in
                    let waiters = guarded.withLock { guarded -> [CheckedContinuation<Void, Never>] in
                        do {
                            if let found = try body(&guarded.value) {
                                look = .found(found)
                                return guarded.wakeAll() + [continuation]
                            }
                        } catch {
                            look = .failed(error)
                            return [continuation]
                        }
                        if guarded.expired.contains(id) {
                            look = .expired
                            return [continuation]
                        }
                        if Task.isCancelled {
                            look = .failed(CancellationError())
                            return [continuation]
                        }
                        guarded.waiters[id] = continuation
                        return []
                    }
                    for waiter in waiters { waiter.resume() }
                }
            } onCancel: {
                guarded.withLock { $0.waiters.removeValue(forKey: id) }?.resume()
            }
            switch look {
            case .found(let found): return found
            case .failed(let error): throw error
            case .expired: return nil
            case .again: continue
            }
        }
    }
}
