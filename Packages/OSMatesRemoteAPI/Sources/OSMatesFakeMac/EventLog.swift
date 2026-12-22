import OSMatesRemoteAPI
import OpenAPIRuntime
import Synchronization

// Events of one run of the Mac's service. An ID names the run too, so one from before a restart is known as such.
public final class EventLog: Sendable {
    public typealias Event = ServerSentEventWithJSONData<Components.Schemas.Event>

    private struct Stream {
        var caller: String
        var events: AsyncStream<Event>.Continuation
    }

    private struct State {
        // The number of the first event kept.
        var first = 1
        var kept: [(kind: Components.Schemas.EventKind, data: Components.Schemas.Event)] = []
        var streams: [Int: Stream] = [:]
        var streamCount = 0
        var last: Int { first + kept.count - 1 }
    }

    static let streamsPerCaller = 2

    private let run: String
    private let capacity: Int
    private let slack: Int
    private let state = Mutex(State())

    // `slack` is how many events a reader may be behind before its stream ends.
    init(run: String, capacity: Int = 2000, slack: Int = 256) {
        self.run = run
        self.capacity = capacity
        self.slack = slack
    }

    public func publish(_ kind: Components.Schemas.EventKind, _ data: Components.Schemas.Event) {
        let slow = state.withLock { state in
            state.kept.append((kind, data))
            if state.kept.count > capacity {
                state.kept.removeFirst()
                state.first += 1
            }
            let event = event(kind, data, id(state.last))
            var slow: [AsyncStream<Event>.Continuation] = []
            for (number, stream) in state.streams {
                guard case .dropped = stream.events.yield(event) else { continue }
                slow.append(stream.events)
                state.streams[number] = nil
            }
            return slow
        }
        // Outside the lock, which their onTermination takes.
        for stream in slow { stream.finish() }
    }

    func stream(after id: String?, for caller: String) -> AsyncStream<Event> {
        let (stream, oldest) = state.withLock { state in
            var events: [Event] = []
            if let id {
                if let seen = number(id), (state.first - 1...state.last).contains(seen) {
                    for number in (seen + 1)..<(state.last + 1) {
                        let kept = state.kept[number - state.first]
                        events.append(event(kept.kind, kept.data, self.id(number)))
                    }
                } else {
                    events.append(event(.init(.resync), .init(), self.id(state.last)))
                }
            }
            events.append(event(.init(.caughtUp), .init(), self.id(state.last)))

            let (stream, continuation) = AsyncStream.makeStream(
                of: Event.self, bufferingPolicy: .bufferingOldest(events.count + slack))
            for event in events { continuation.yield(event) }
            state.streamCount += 1
            let number = state.streamCount
            state.streams[number] = Stream(caller: caller, events: continuation)
            continuation.onTermination = { [weak self] _ in
                self?.state.withLock { _ = $0.streams.removeValue(forKey: number) }
            }
            let own = state.streams.filter { $0.value.caller == caller }.keys
            let oldest = own.count > Self.streamsPerCaller ? own.min() : nil
            return (stream, oldest.flatMap { state.streams.removeValue(forKey: $0) })
        }
        oldest?.events.finish()
        return stream
    }

    // As a connection that was cut.
    public func cut() {
        let streams = state.withLock { state in
            defer { state.streams = [:] }
            return Array(state.streams.values)
        }
        for stream in streams { stream.events.finish() }
    }

    private func event(
        _ kind: Components.Schemas.EventKind, _ data: Components.Schemas.Event, _ id: String
    ) -> Event { Event(event: kind.text, data: data, id: id) }

    private func id(_ number: Int) -> String { "\(run)-\(number)" }

    private func number(_ id: String) -> Int? {
        id.hasPrefix("\(run)-") ? Int(id.dropFirst(run.count + 1)) : nil
    }
}
