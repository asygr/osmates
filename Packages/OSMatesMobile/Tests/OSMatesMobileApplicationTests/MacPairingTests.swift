import Foundation
import OSMatesMobileDomain
import OSMatesMobileTesting
import Testing

@testable import OSMatesMobileApplication

@Suite(.timeLimit(.minutes(1))) struct MacPairingTests {
    let service = FakePairing()
    let store = MemoryStore()
    let library: MacLibrary
    let pairing: MacPairing
    let address = PairingTarget.address(MacAddress(host: "a"))

    init() {
        library = MacLibrary(store: store, connector: ScriptedConnector(), paths: FakePaths(), clock: ManualClock())
        pairing = MacPairing(
            service: service, library: library, device: DeviceDescription(name: "iPhone", kind: .iPhone, model: ""))
    }

    @Test func aTypedAddressNeedsAYesHereToo() async throws {
        await library.start()
        #expect(try await pairing.ask(address) == "642338")
        service.allow()
        let mac = Task { try await pairing.added() }
        try await Task.sleep(for: .milliseconds(100))
        #expect(await store.macs.isEmpty)
        await pairing.digitsMatch()

        #expect(try await mac.value.id == "studio")
        #expect(await store.macs.map(\.id) == ["studio"])
        await library.stop()
    }

    @Test func otherDigitsAddNothingEvenAfterTheMacsYes() async throws {
        await library.start()
        _ = try await pairing.ask(address)
        service.allow()
        let mac = Task { try await pairing.added() }
        try await Task.sleep(for: .milliseconds(100))
        await pairing.cancel()

        await #expect(throws: PairingFailure.otherDigits) { _ = try await mac.value }
        #expect(await store.macs.isEmpty)
        #expect(service.isCancelled)
        await library.stop()
    }

    @Test func aCodeNeedsTheMacsYesAlone() async throws {
        await library.start()
        _ = try await pairing.ask(.code(try service.code(in: "code")))
        service.allow()

        #expect(try await pairing.added().id == "studio")
        await library.stop()
    }

    @Test func keysAreMadeForTheFirstMacOnly() async throws {
        await library.start()
        _ = try await pairing.ask(address)
        try await library.add(.sample())
        _ = try await pairing.ask(address)

        #expect(service.madeKeys == [true, false])
        await library.stop()
    }

    @Test func aListThatCannotBeWrittenIsAFailure() async throws {
        let broken = MacLibrary(store: MemoryStore(isBroken: true), connector: ScriptedConnector(), paths: FakePaths())
        await broken.start()
        let pairing = MacPairing(
            service: service, library: broken, device: DeviceDescription(name: "iPhone", kind: .iPhone, model: ""))
        _ = try await pairing.ask(.code(try service.code(in: "code")))
        service.allow()

        await #expect(throws: PairingFailure.notSaved) { _ = try await pairing.added() }
        await broken.stop()
    }
}
