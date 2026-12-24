import Foundation
import OSMatesMobileDomain
import OSMatesMobileTesting
import Testing

@testable import OSMatesMobileApplication

@Suite(.timeLimit(.minutes(1))) struct WatchPairingTests {
    let connector = ScriptedConnector()
    let link = FakeLink()

    func library(_ macs: [PairedMac] = [.sample()]) async throws -> MacLibrary {
        let library = MacLibrary(
            store: MemoryStore(macs), connector: connector, paths: FakePaths(), clock: ManualClock())
        connector.answer(link, onlyAs: "studio", of: macs.count)
        await library.start()
        link.send(.caughtUp)
        #expect(try await eventually { await library.current("studio") != nil })
        return library
    }

    func state(_ pairing: WatchPairing, _ isRight: @escaping (WatchPairing.State) -> Bool) async -> Bool {
        for await state in pairing.updates where isRight(state) { return true }
        return false
    }

    @Test func theWatchGetsTheMacByItsOwnName() async throws {
        let (library, watch) = (try await library(), FakeWatchLink(.ready(.sample())))
        let pairing = WatchPairing(link: watch, library: library)
        await pairing.start()
        #expect(await state(pairing) { $0.link == .ready(.sample()) && $0.macIDs.isEmpty })

        try await pairing.add(to: "studio", reason: "why")
        #expect(link.watchList == [PairedWatch(id: "watch", name: "Apple Watch")])
        #expect(watch.lastSent?.watchID == "watch")
        #expect(watch.lastSent?.macs.map(\.id) == ["studio"] && watch.lastSent?.macs.first?.deviceID == "watch")

        try await pairing.remove(from: "studio")
        #expect(link.watchList.isEmpty && watch.lastSent?.macs == [])
        await library.stop()
    }

    // The Mac's list counts, not what the iPhone remembers.
    @Test func aWatchThatWasRemovedAtTheMacLosesIt() async throws {
        let old = WatchMacs(watchID: "watch", macs: [.sample()])
        let (library, watch) = (try await library(), FakeWatchLink(.ready(.sample()), sent: old))
        let pairing = WatchPairing(link: watch, library: library)
        await pairing.start()
        #expect(try await eventually { watch.lastSent?.macs == [] })
        await library.stop()
    }

    @Test func aMacOutOfReachKeepsTheWatch() async throws {
        let mini = PairedMac.sample("mini")
        let old = WatchMacs(watchID: "watch", macs: [mini])
        let (library, watch) = (try await library([.sample(), mini]), FakeWatchLink(.ready(.sample()), sent: old))
        let pairing = WatchPairing(link: watch, library: library)
        await pairing.start()
        #expect(await state(pairing) { $0.macIDs == ["mini"] })
        await library.stop()
    }

    // Its app was installed anew, and the old keys are gone.
    @Test func aWatchWithNewKeysBeginsWithNothing() async throws {
        let old = WatchMacs(watchID: "old", macs: [.sample()])
        let (library, watch) = (try await library(), FakeWatchLink(.ready(.sample()), sent: old))
        link.set(watches: [PairedWatch(id: "old", name: "Apple Watch")])
        let pairing = WatchPairing(link: watch, library: library)
        await pairing.start()
        #expect(try await eventually { watch.lastSent == WatchMacs(watchID: "watch", macs: []) })
        await library.stop()
    }

    @Test func withoutAWatchNothingIsAsked() async throws {
        let library = try await library()
        let pairing = WatchPairing(link: FakeWatchLink(.noApp), library: library)
        await #expect(throws: MacFailure.unreachable) { try await pairing.add(to: "studio", reason: "") }
        #expect(link.watchList.isEmpty)
        await library.stop()
    }

    // MARK: - The Watch's list

    @Test func theIPhonesListTakesThePlaceOfTheOldOne() async throws {
        let library = try await library()
        #expect(await library.macs.map(\.id) == ["studio"])
        await library.replace(with: [.sample(), .sample("mini")])
        #expect(await library.macs.map(\.id) == ["studio", "mini"])
        // Its connection went on.
        #expect(await library.current("studio") != nil && !link.isClosed)
        await library.replace(with: [.sample("mini")])
        #expect(await library.macs.map(\.id) == ["mini"])
        #expect(try await eventually { link.isClosed })
        await library.stop()
    }
}

@Suite struct GlanceTests {
    let now = Date(timeIntervalSince1970: 1_790_000_000)

    func mac(readAt: Date?) -> Glance.Mac {
        Glance.Mac(
            id: "studio", name: "Mac Studio", readAt: readAt,
            machines: [
                .init(id: "a", name: "Off", state: .off),
                .init(id: "b", name: "On", state: .running, agent: "Codex"),
            ])
    }

    @Test func anAgentIsNamedOnlyWhileThatIsNews() {
        #expect(mac(readAt: now).machines(at: now + 60).map(\.agent) == ["Codex", nil])
        #expect(mac(readAt: now).machines(at: now + 900).map(\.agent) == [nil, nil])
        #expect(mac(readAt: nil).machines(at: now).map(\.name) == ["On", "Off"])
    }

    @Test func aQuestionThatIsOverIsntCounted() {
        func question(_ id: String, _ end: Date) -> Glance.Question {
            .init(
                id: QuestionReference(macID: "studio", questionID: id), agent: "Codex", machineName: nil, expiresAt: end
            )
        }
        let glance = Glance(macs: [mac(readAt: now)], questions: [question("2", now + 90), question("1", now + 30)])
        #expect(glance.waiting(at: now).map(\.id.questionID) == ["1", "2"])
        #expect(glance.waiting(at: now + 30).map(\.id.questionID) == ["2"])
        #expect(glance.changes(after: now) == [now + 30, now + 90, now + 900])
        #expect(glance.changes(after: now + 900).isEmpty)
    }

    @Test func aLinkLeadsWhereItWasMadeFor() throws {
        let machine = GlanceLink.machine(MachineReference(macID: "a+b/&=", machineID: "m 1"))
        let question = GlanceLink.question(QuestionReference(macID: "m", questionID: "q"))
        for link in [machine, question, .machines, .questions] {
            #expect(GlanceLink(try #require(link.url)) == link)
        }
        for text in ["https://questions", "osmates-widget://question", "osmates-widget://delete?mac=a&id=b"] {
            #expect(GlanceLink(try #require(URL(string: text))) == nil, "\(text)")
        }
    }
}
