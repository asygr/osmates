import Foundation
import OSMatesDomain
import Synchronization

// The boundary between a view's input and its end: one lock over whether the view is open. A hand-off runs inside it
// only while the view is open and before the item's deadline, read once the lock is held; `close` takes the same lock,
// so a hand-off already under way submits before `close` returns and none submits after (ADR-0174).
//
// A lock, not an actor: the engine's input runs on the generic executor and Virtualization.framework's on the main
// actor, while the view ends on the runner's, so only a lock orders them the same way on both.
public final class ViewInputGate: Sendable {
    public enum Admission: Hashable, Sendable {
        case delivered
        case closed
        case expired
    }

    private let now: @Sendable () -> ContinuousClock.Instant
    // Whether the other process closed the view's socket. Its end is read here, where input is handed over: the message
    // that says so waits behind the input that came before it, also in a worker that was hung.
    private let hasLeft: @Sendable () -> Bool
    private let open = Mutex(true)

    public init(
        now: @escaping @Sendable () -> ContinuousClock.Instant = { .now },
        hasLeft: @escaping @Sendable () -> Bool = { false }
    ) {
        self.now = now
        self.hasLeft = hasLeft
    }

    public var isOpen: Bool { open.withLock { $0 } && !hasLeft() }

    public func deadline(at instant: ContinuousClock.Instant) -> InputDeadline {
        InputDeadline(instant: instant, gate: self)
    }

    // The hand-off is the held-state change and the submission, synchronous, with nothing awaited inside.
    public func admit(before deadline: ContinuousClock.Instant, _ handOff: () throws -> Void) throws -> Admission {
        try open.withLock { (isOpen: inout Bool) throws -> Admission in
            guard isOpen, !hasLeft() else { return .closed }
            guard now() <= deadline else { return .expired }
            try handOff()
            return .delivered
        }
    }

    public func close() {
        open.withLock { $0 = false }
    }

    // The checks before the boundary, which only stop an item early.
    public func isLive(before deadline: ContinuousClock.Instant) -> Bool {
        isOpen && now() <= deadline
    }
}

// What each of a view's items carries down to where it reaches the machine.
public struct InputDeadline: Sendable {
    public let instant: ContinuousClock.Instant
    public let gate: ViewInputGate

    public func admit(_ handOff: () throws -> Void) throws -> ViewInputGate.Admission {
        try gate.admit(before: instant, handOff)
    }

    public var isLive: Bool { gate.isLive(before: instant) }
}
