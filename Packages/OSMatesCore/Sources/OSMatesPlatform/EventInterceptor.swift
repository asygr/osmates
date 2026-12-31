import AppKit

// The worker's app, whose interceptors get each event before any local monitor: Virtualization.framework's display view
// adds one that takes a running machine's keys, and AppKit calls monitors in no fixed order (ADR-0048).
public final class InterceptingApplication: NSApplication {
    override public func sendEvent(_ event: NSEvent) {
        guard let event = EventInterceptors.shared.answer(event) else { return }
        super.sendEvent(event)
    }
}

@MainActor
public final class EventInterceptors {
    public static let shared = EventInterceptors()

    private var interceptors: [(id: UUID, mask: NSEvent.EventTypeMask, answer: (NSEvent) -> NSEvent?)] = []

    public init() {}

    // Nil when an interceptor took the event.
    public func answer(_ event: NSEvent) -> NSEvent? {
        var event = event
        for interceptor in interceptors where interceptor.mask.contains(.init(type: event.type)) {
            // One that an earlier interceptor's handling removed is not asked.
            guard interceptors.contains(where: { $0.id == interceptor.id }) else { continue }
            guard let next = interceptor.answer(event) else { return nil }
            event = next
        }
        return event
    }

    fileprivate func add(
        _ id: UUID, matching mask: NSEvent.EventTypeMask, answer: @escaping (NSEvent) -> NSEvent?
    ) {
        interceptors.append((id, mask, answer))
    }

    fileprivate func remove(_ id: UUID) {
        interceptors.removeAll { $0.id == id }
    }
}

// As a LocalEventMonitor, its owner's nil ends the event.
@MainActor
public final class EventInterceptor {
    private let id = UUID()
    private let interceptors: EventInterceptors

    public init<Owner: AnyObject>(
        matching mask: NSEvent.EventTypeMask, owner: Owner, in interceptors: EventInterceptors = .shared,
        handle: @escaping @MainActor (Owner, NSEvent) -> NSEvent?
    ) {
        self.interceptors = interceptors
        interceptors.add(id, matching: mask) { [weak owner] event in
            guard let owner else { return event }
            return handle(owner, event)
        }
    }

    public func remove() {
        interceptors.remove(id)
    }

    isolated deinit {
        remove()
    }
}
