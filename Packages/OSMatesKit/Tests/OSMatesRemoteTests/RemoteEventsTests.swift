import Foundation
import OSMatesApplication
import OSMatesDomain
import OSMatesExpectations
import OSMatesTesting
import Testing

@testable import OSMatesRemote

// A device's event streams, over osmatesd's log in this process (docs/remote-protocol.md section 6).
@Suite(.timeLimit(.minutes(1))) struct RemoteEventsTests {
    struct Log: DeviceCallService {
        let events = DeviceEventLog(run: "a1")
        let refusal = Shared<DeviceRefusalReason?>(nil)
        // As when osmatesd ends.
        let isGone = Shared(false)

        func answer(_ call: DeviceCall) async throws -> DeviceReply {
            guard case .events(let last, _, let wait) = call else { return .refused(.notAdmitted) }
            if let refusal = refusal.withLock({ $0 }) { return .refused(refusal) }
            let page = await events.events(after: last, waiting: wait)
            if isGone.withLock({ $0 }) { throw ServiceError.controlFailed("osmatesd ended") }
            return .events(page)
        }
    }

    let log = Log()
    let phone = DeviceWorld.device().id

    func names(_ stream: AsyncStream<RemoteEvents.Event>, until last: String) async -> [String] {
        var names: [String] = []
        for await event in stream {
            names.append(event.event ?? "")
            if event.event == last { break }
        }
        return names
    }

    @Test func aStreamSaysWhatWasMissedThenWhatComes() async throws {
        log.events.add(ServedEvent(.machineCreated, machine: VirtualMachineID()))
        let stream = try await RemoteEvents(service: log).stream(after: "a1-0", for: phone)
        var events = stream.makeAsyncIterator()
        #expect(await events.next()?.event == "machineCreated")
        #expect(await events.next()?.event == "caughtUp")
        let job = JobID()
        log.events.add(ServedEvent(.jobChanged, job: job))
        let next = await events.next()
        #expect(next?.event == "jobChanged" && next?.id == "a1-2" && next?.data?.jobId == job.description)
    }

    // The heartbeat has no ID, so a client never goes on from one.
    @Test func aSilentStreamBeats() async throws {
        let events = RemoteEvents(service: log, silence: .milliseconds(5))
        var stream = try await events.stream(after: nil, for: phone).makeAsyncIterator()
        #expect(await stream.next()?.event == "caughtUp")
        let beat = await stream.next()
        #expect(beat?.event == "heartbeat" && beat?.id == nil)
    }

    @Test func aThirdStreamEndsTheOldestOfItsDevice() async throws {
        let events = RemoteEvents(service: log)
        let other = try await events.stream(after: nil, for: DeviceWorld.device().id)
        let first = try await events.stream(after: nil, for: phone)
        let second = try await events.stream(after: nil, for: phone)
        let third = try await events.stream(after: nil, for: phone)
        var count = 0
        for await _ in first { count += 1 }
        #expect(count == 1)
        log.events.add(ServedEvent(.macChanged))
        for stream in [other, second, third] {
            #expect(await names(stream, until: "macChanged") == ["caughtUp", "macChanged"])
        }
    }

    @Test func aReaderThatIsTooSlowIsLetGo() async throws {
        let stream = try await RemoteEvents(service: log, slack: 4).stream(after: nil, for: phone)
        for _ in 0..<20 { log.events.add(ServedEvent(.machineCreated, machine: VirtualMachineID())) }
        // The stream ends by itself, with what it held.
        var last: String?
        for await event in stream { last = event.id }
        let page = await log.events.events(after: last, waiting: .zero)
        #expect(!page.isResync && !page.items.isEmpty)
    }

    @Test func everyStreamHearsThatTheMacStops() async throws {
        let events = RemoteEvents(service: log, silence: .milliseconds(20))
        let closed = try await events.stream(after: nil, for: phone)
        events.close()
        #expect(await names(closed, until: "stopping").last == "stopping")
        let ended = try await events.stream(after: nil, for: phone)
        log.isGone.withLock { $0 = true }
        #expect(await names(ended, until: "stopping").last == "stopping")
    }

    @Test func aDeviceThatIsNotPairedGetsNoStream() async throws {
        log.refusal.withLock { $0 = .notPaired }
        await #expect(throws: (any Error).self) {
            _ = try await RemoteEvents(service: log).stream(after: nil, for: phone)
        }
    }
}
