import Foundation
import OSMatesMobileDomain
import OSMatesMobileTesting
import Synchronization
import Testing

@testable import OSMatesMobileApplication

@Suite(.timeLimit(.minutes(1))) struct MacKeeperTests {
    let connector = ScriptedConnector()
    let clock = ManualClock()
    let keeper: MacKeeper
    let shown: AsyncStream<MacSnapshot>

    init() {
        let (shown, show) = AsyncStream.makeStream(of: MacSnapshot.self)
        self.shown = shown
        keeper = MacKeeper(
            mac: .sample(), connector: connector, clock: clock, now: { .distantPast },
            changed: { show.yield($0) })
    }

    // The next snapshot that is so. Older ones are dropped.
    func next(_ isIt: (MacSnapshot) -> Bool) async throws -> MacSnapshot {
        for await snapshot in shown where isIt(snapshot) { return snapshot }
        throw CancellationError()
    }

    @Test func connectsThenReads() async throws {
        let link = FakeLink(machines: [.init(id: "m1", name: "Debian", state: .running)])
        connector.answer(link)
        await keeper.connect()
        let connected = try await next { $0.state.isConnected }
        #expect(connected.machines == nil && connected.details?.appVersion == "0.9.0")

        link.send(.caughtUp, id: "r1-0")
        let read = try await next { $0.machines != nil }
        #expect(read.machines?.map(\.name) == ["Debian"] && read.connection == 1)
        await keeper.stop()
    }

    @Test func waitsTwiceAsLongEachTimeUpToAMinute() async throws {
        await keeper.connect()
        for seconds in [2, 4, 8, 16, 32, 60, 60] {
            connector.answer(.unreachable)
            #expect(await clock.nextSleep() == .seconds(seconds))
            clock.advance(by: .seconds(seconds))
        }
        await keeper.stop()
    }

    @Test func keepsTheReasonWhileItTriesAgain() async throws {
        connector.answer(.localNetworkDenied)
        await keeper.connect()
        #expect(try await next { $0.state != .connecting(after: nil) }.state == .failed(.localNetworkDenied))
        _ = await clock.nextSleep()
        clock.advance(by: .seconds(2))
        #expect(
            try await next { $0.state != .failed(.localNetworkDenied) }.state == .connecting(after: .localNetworkDenied)
        )
        await keeper.stop()
    }

    @Test func goesOnAfterTheLastEvent() async throws {
        let (first, second) = (FakeLink(), FakeLink())
        connector.answer(first)
        await keeper.connect()
        first.send(.caughtUp, id: "r1-4")
        first.send(.machine("m1"), id: "r1-5")
        first.send(.nothing)
        #expect(try await eventually { await keeper.snapshot.changes == ["m1": 1] })
        first.end()
        connector.answer(second)
        #expect(await clock.nextSleep() == .seconds(2))
        clock.advance(by: .seconds(2))

        #expect(try await eventually { second.resumedAfter == ["r1-5"] })
        #expect(first.isClosed)
        await keeper.stop()
    }

    @Test func aCutIsNoFailureUntilTheNextTryFails() async throws {
        let link = FakeLink()
        connector.answer(link)
        await keeper.connect()
        _ = try await next { $0.state.isConnected }
        link.end()
        #expect(try await next { !$0.state.isConnected }.state == .connecting(after: nil))
        _ = await clock.nextSleep()
        connector.answer(.unreachable)
        clock.advance(by: .seconds(2))
        #expect(try await next { $0.state.failure != nil }.state == .failed(.unreachable))
        await keeper.stop()
    }

    @Test func oneRefusedHandshakeMeansNothingAndThreeSaySo() async throws {
        await keeper.connect()
        var seen: [ConnectionState] = []
        for _ in 0..<3 {
            connector.answer(.endedAfterKey)
            _ = await clock.nextSleep()
            seen.append(await keeper.snapshot.state)
            clock.advance(by: .seconds(60))
        }
        #expect(seen == [.failed(.unreachable), .failed(.unreachable), .failed(.maybeRemoved)])
        await keeper.stop()
    }

    @Test(arguments: [MacFailure.removed, .keys(.lost)]) func stopsTryingWhenOnlyAPersonCanHelp(
        _ failure: MacFailure
    ) async throws {
        connector.answer(failure)
        await keeper.connect()
        #expect(try await next { $0.state.failure != nil }.state == .failed(failure))
        await keeper.stop()

        #expect(connector.requests.count == 1)
    }

    @Test func forgetsWhatItReadWhenTooMuchWasMissed() async throws {
        let link = FakeLink(machines: [.init(id: "m1", name: "Debian", state: .running)])
        connector.answer(link)
        await keeper.connect()
        link.send(.caughtUp, id: "r1-0")
        _ = try await next { $0.machines?.count == 1 }
        link.set(machines: [])
        link.send(.resync, id: "r2-0")
        link.send(.caughtUp, id: "r2-0")

        #expect(try await next { $0.connection == 2 && $0.machines != nil }.machines == [])
        await keeper.stop()
    }

    @Test func manyEventsAreFewReads() async throws {
        let link = FakeLink()
        connector.answer(link)
        await keeper.connect()
        for number in 0..<500 { link.send(.machine("m1"), id: "r1-\(number)") }
        #expect(try await eventually { await keeper.snapshot.changes["m1"] == 500 })
        #expect(try await eventually { link.readCount > 0 })
        #expect(link.readCount < 500)
        await keeper.stop()
    }

    @Test func aReadThatFailsEndsTheConnection() async throws {
        let link = FakeLink()
        link.refuse(.removed)
        connector.answer(link)
        await keeper.connect()
        link.send(.caughtUp, id: "r1-0")

        #expect(try await next { $0.state.failure != nil }.state == .failed(.removed))
        await keeper.stop()
    }

    @Test func pausesAndComesBack() async throws {
        let (first, second) = (FakeLink(), FakeLink())
        connector.answer(first)
        await keeper.connect()
        _ = try await next { $0.state.isConnected }
        await keeper.pause()
        _ = try await next { $0.state == .paused }
        #expect(first.isClosed)

        connector.answer(second)
        await keeper.connect()
        _ = try await next { $0.state.isConnected }
        #expect(connector.requests.count == 2)
        await keeper.stop()
    }

    @Test func remembersWhereTheMacAnswered() async throws {
        let vpn = MacAddress(host: "100.64.0.1", kind: .vpn)
        connector.answer(FakeLink(), at: vpn, addresses: [vpn])
        await keeper.connect()
        let mac = try await next { $0.state.isConnected }.mac

        #expect(mac.lastAddress == vpn && mac.addresses == [vpn])
        await keeper.stop()
    }

    @Test func keepsAnAddressThatTheMacDoesNotKnow() async throws {
        let local = MacAddress(host: "mac-studio.local", kind: .localName)
        let typed = MacAddress(host: "studio.example")
        connector.answer(FakeLink(), at: typed, addresses: [local])
        await keeper.connect()
        let mac = try await next { $0.state.isConnected }.mac

        #expect(mac.lastAddress == typed && mac.addresses == [local, typed])
        await keeper.stop()
    }

    @Test func takesTheKindOfAnAddressFromTheMac() async throws {
        let vpn = MacAddress(host: "100.64.0.1", kind: .vpn)
        connector.answer(FakeLink(), at: MacAddress(host: "100.64.0.1"), addresses: [vpn])
        await keeper.connect()
        let mac = try await next { $0.state.isConnected }.mac

        #expect(mac.lastAddress == vpn && mac.addresses == [vpn])
        await keeper.stop()
    }

    @Test func aChangeOfTheMacIsReadAgain() async throws {
        let vpn = MacAddress(host: "100.64.0.1", kind: .vpn)
        let link = FakeLink()
        connector.answer(link)
        await keeper.connect()
        link.send(.caughtUp, id: "r1-0")
        let before = try await next { $0.isCurrent }
        #expect(before.mac.name == "Mac Studio")
        let old = before.mac.addresses[0]
        link.set(details: MacDetails(name: "Studio", macOSVersion: "27.2", appVersion: "1.0", addresses: [old, vpn]))
        link.send(.mac, id: "r1-1")

        let after = try await next { $0.mac.name == "Studio" }
        #expect(after.mac.addresses == [old, vpn] && after.mac.appVersion == "1.0")
        #expect(after.details?.macOSVersion == "27.2" && after.state == .connected(old))
        #expect(link.readCount == 1)
        await keeper.stop()
    }

    @Test func machinesAreCurrentOnlyOnceReadOverThisConnection() async throws {
        let (first, second) = (FakeLink(), FakeLink())
        connector.answer(first)
        await keeper.connect()
        first.send(.caughtUp, id: "r1-0")
        _ = try await next { $0.isCurrent }
        await keeper.pause()
        #expect(try await next { $0.state == .paused }.isCurrent == false)
        connector.answer(second)
        await keeper.connect()
        let connected = try await next { $0.state.isConnected }
        #expect(!connected.isCurrent && connected.machines != nil)
        second.send(.caughtUp, id: "r1-0")

        #expect(try await next { $0.isCurrent }.state.isConnected)
        await keeper.stop()
    }

    @Test func aReadWithoutAConnectionSaysWhy() async throws {
        connector.answer(.noNetwork)
        await keeper.connect()
        _ = try await next { $0.state.failure != nil }

        await #expect(throws: MacFailure.noNetwork) {
            _ = try await keeper.read { link throws(MacFailure) in try await link.machines() }
        }
        await keeper.stop()
    }
}
