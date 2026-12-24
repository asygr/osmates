import Foundation
import OSMatesMobileDomain
import OSMatesMobileTesting
import Testing

@testable import OSMatesMobileApplication

@Suite(.timeLimit(.minutes(1))) struct MacLibraryTests {
    let connector = ScriptedConnector()
    let paths = FakePaths()

    func library(_ store: MemoryStore) -> MacLibrary {
        MacLibrary(store: store, connector: connector, paths: paths, clock: ManualClock())
    }

    func connected(_ library: MacLibrary, _ id: String = "studio") async throws -> Bool {
        try await eventually {
            await (try? library.read(id) { link throws(MacFailure) in try await link.machines() }) != nil
        }
    }

    @Test func aListThatCannotBeReadIsNotWrittenOver() async throws {
        let store = MemoryStore([.sample()], isBroken: true)
        let library = library(store)
        await library.start()
        var updates = library.updates.makeAsyncIterator()
        #expect(await updates.next() == .unreadable)
        await #expect(throws: CocoaError.self) { try await library.add(.sample("mini")) }

        await store.repair()
        await library.enterForeground()
        #expect(await library.macs.map(\.id) == ["studio"])
        await library.stop()
    }

    @Test func aMacPairedAgainTakesItsPlace() async throws {
        let store = MemoryStore([.sample(), .sample("mini")])
        let library = library(store)
        await library.start()
        try await library.add(.sample(name: "New Studio"))

        #expect(await store.macs.map(\.name) == ["New Studio", "Mac Studio"])
        #expect(await library.macs.map(\.id) == ["studio", "mini"])
        await library.stop()
    }

    @Test func removingTellsTheMac() async throws {
        let (store, link) = (MemoryStore([.sample()]), FakeLink())
        let library = library(store)
        connector.answer(link)
        await library.start()
        #expect(try await connected(library))

        #expect(try await library.remove("studio") == .fromBoth)
        #expect(link.isRemoved && link.isClosed)
        #expect(await store.macs.isEmpty)
        await library.stop()
    }

    @Test func removingAMacOutOfReachSaysThatItStillKnowsTheDevice() async throws {
        let store = MemoryStore([.sample()])
        let library = library(store)
        await library.start()

        #expect(try await library.remove("studio") == .fromThisDevice)
        #expect(await store.macs.isEmpty)
        await library.stop()
    }

    @Test func aNewNetworkConnectsAgain() async throws {
        let library = library(MemoryStore([.sample()]))
        let (first, second) = (FakeLink(), FakeLink())
        connector.answer(first)
        await library.start()
        paths.change(to: ["en0"])
        #expect(try await connected(library))
        #expect(!first.isClosed)
        connector.answer(second)
        paths.change(to: ["pdp_ip0"])

        #expect(try await eventually { first.isClosed && !second.resumedAfter.isEmpty })
        await library.stop()
    }

    @Test func nothingConnectsInTheBackground() async throws {
        let library = library(MemoryStore([.sample()]))
        let link = FakeLink()
        connector.answer(link)
        await library.start()
        #expect(try await connected(library))
        await library.enterBackground()
        #expect(try await eventually { link.isClosed })
        paths.change(to: ["en0"])
        paths.change(to: ["en1"])
        try await library.add(.sample("mini"))
        #expect(connector.requests.count == 1)

        connector.answer(FakeLink())
        connector.answer(FakeLink())
        await library.enterForeground()
        #expect(try await connected(library, "mini"))
        await library.stop()
    }

    @Test func aNewAddressIsKept() async throws {
        let store = MemoryStore([.sample()])
        let library = library(store)
        let address = MacAddress(host: "192.168.1.9", kind: .localNetwork)
        connector.answer(FakeLink(), at: address, addresses: [address])
        await library.start()

        #expect(try await eventually { await store.macs.first?.lastAddress == address })
        await library.stop()
    }
}
