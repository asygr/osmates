import Foundation
import OSMatesApplication
import OSMatesDomain
import OSMatesRemoteAPI
import OSMatesRemoteProtocol
import OpenAPIRuntime

// Each device's event streams, which follow osmatesd's log (docs/remote-protocol.md section 6).
final class RemoteEvents: Sendable {
    typealias Event = ServerSentEventWithJSONData<Schemas.Event>

    private struct Stream {
        var device: RemoteDeviceID
        var events: AsyncStream<Event>.Continuation
    }

    private struct State {
        var streams: [Int: Stream] = [:]
        var count = 0
    }

    static let streamsOfOneDevice = 2

    private let service: any DeviceCallService
    private let silence: Duration
    // How many events a reader may be behind before its stream ends.
    private let slack: Int
    private let state = Shared(State())

    init(service: any DeviceCallService, silence: Duration = .seconds(10), slack: Int = 256) {
        (self.service, self.silence, self.slack) = (service, silence, slack)
    }

    // The first read is the request's own: what it is refused with is the answer.
    func stream(after last: String?, for device: RemoteDeviceID) async throws -> AsyncStream<Event> {
        let missed = try await read(after: last, for: device, wait: .zero)
        let (stream, events) = AsyncStream.makeStream(
            of: Event.self, bufferingPolicy: .bufferingOldest(missed.items.count + slack))
        for event in Self.events(of: missed) + [Self.caughtUp(missed.next)] { events.yield(event) }
        let (number, oldest) = state.withLock { state in
            state.count += 1
            state.streams[state.count] = Stream(device: device, events: events)
            let own = state.streams.filter { $0.value.device == device }.keys
            let oldest = own.count > Self.streamsOfOneDevice ? own.min() : nil
            return (state.count, oldest.flatMap { state.streams.removeValue(forKey: $0) })
        }
        oldest?.events.finish()
        let following = Task { await follow(events, for: device, from: missed.next) }
        events.onTermination = { [state] _ in
            following.cancel()
            state.withLock { _ = $0.streams.removeValue(forKey: number) }
        }
        return stream
    }

    private func follow(
        _ events: AsyncStream<Event>.Continuation, for device: RemoteDeviceID, from last: String
    ) async {
        var last = last
        while !Task.isCancelled {
            guard let page = try? await read(after: last, for: device, wait: silence) else {
                events.yield(Event(event: Schemas.EventKind(.stopping).text, data: .init()))
                break
            }
            var next = Self.events(of: page)
            if page.isResync { next.append(Self.caughtUp(page.next)) }
            if next.isEmpty { next = [Event(event: Schemas.EventKind(.heartbeat).text, data: .init())] }
            last = page.next
            // One that reads too slowly comes back with the last it has.
            let isBehind = next.contains { event in
                if case .enqueued = events.yield(event) { false } else { true }
            }
            if isBehind { break }
        }
        events.finish()
    }

    private func read(after last: String?, for device: RemoteDeviceID, wait: Duration) async throws -> ServedEvents {
        switch try await service.answer(.events(after: last, by: device, wait: wait)) {
        case .events(let events): return events
        case .refused(let reason): throw ProblemError(reason)
        default: throw ProblemError(500, .internalError, "Something went wrong on this Mac.")
        }
    }

    private static func caughtUp(_ id: String) -> Event {
        Event(event: Schemas.EventKind(.caughtUp).text, data: .init(), id: id)
    }

    private static func events(of page: ServedEvents) -> [Event] {
        let resync = page.isResync ? [Event(event: Schemas.EventKind(.resync).text, data: .init(), id: page.next)] : []
        return resync
            + page.items.map { item in
                let event = item.event
                return Event(
                    event: event.kind.rawValue,
                    data: .init(
                        machineId: event.machine?.description, creationId: event.creation?.description,
                        questionId: event.question, jobId: event.job?.description,
                        changed: event.changed.isEmpty ? nil : event.changed.map { .init(text: $0.rawValue) }),
                    id: item.id)
            }
    }

    // This Mac stops serving: each client is told, and its stream ends.
    func close() {
        let streams = state.withLock { state in
            defer { state.streams = [:] }
            return state.streams.values.map(\.events)
        }
        for events in streams {
            events.yield(Event(event: Schemas.EventKind(.stopping).text, data: .init()))
            events.finish()
        }
    }
}
