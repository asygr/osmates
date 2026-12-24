import CryptoKit
import Foundation
import OSMatesDomain
import OSMatesExpectations
import OSMatesTesting
import Synchronization
import Testing

@testable import OSMatesApplication

// The Macs this one is a device of, in osmatesd (ADR-0279).
@Suite(.timeLimit(.minutes(1))) struct KnownMacsTests {
    final class Store: KnownMacStore {
        let book = Mutex(KnownMacBook())
        let keys = Mutex<MacDeviceKeys?>(nil)
        let isBroken = Mutex(false)

        func knownMacs() throws -> KnownMacBook { book.withLock { $0 } }
        func save(_ book: KnownMacBook) throws {
            if isBroken.withLock({ $0 }) { throw CocoaError(.fileWriteOutOfSpace) }
            self.book.withLock { $0 = book }
        }
        func deviceKeys() throws -> MacDeviceKeys? { keys.withLock { $0 } }
        func save(_ keys: MacDeviceKeys) throws { self.keys.withLock { $0 = keys } }
    }

    final class Maker: MacDeviceKeyMaker {
        let hasPassword = Mutex(true)

        func makeAnswerKey() throws -> MacDeviceKeys.Key { Self.key() }
        func makeConfirmationKey() throws -> MacDeviceKeys.Key? { hasPassword.withLock { $0 } ? Self.key() : nil }

        private static func key() -> MacDeviceKeys.Key {
            let key = P256.Signing.PrivateKey()
            return .init(wrapped: key.rawRepresentation, publicKey: key.publicKey.x963Representation)
        }
    }

    let store = Store()
    let maker = Maker()
    let dials = Locked<[KnownMacDial]>([])

    static func mac(_ name: String = "Studio") -> KnownMac {
        let signing = P256.Signing.PrivateKey().publicKey
        return KnownMac(
            id: RemoteDeviceID(JWK(signing).thumbprint)!,
            deviceID: RemoteDeviceID(JWK(P256.Signing.PrivateKey().publicKey).thumbprint)!, name: name,
            fingerprint: DeviceFingerprint(spki: Data(name.utf8)), signingKey: signing.x963Representation,
            sealingKey: P256.KeyAgreement.PrivateKey().publicKey.x963Representation,
            addresses: [KnownMacAddress(host: "192.168.1.20", port: 7331)], pairedAt: .now)
    }

    func macs(answering outcome: RemoteDialOutcome = .answered(.open)) -> KnownMacs {
        let macs = KnownMacs(
            store: store, maker: maker, model: "Mac16,10",
            timing: .init(poll: .milliseconds(5), arrival: .milliseconds(20)))
        macs.dial { [dials] dial, _ in
            dials.withLock { $0.append(dial.to) }
            return (outcome, nil)
        }
        return macs
    }

    @Test func aMacIsKeptUpdatedAndForgottenByNameOrID() async throws {
        let macs = macs()
        var studio = Self.mac()
        try await macs.addKnownMac(studio)
        let list = try await macs.knownMacs(after: nil, waiting: .zero)
        #expect(list.macs == [studio])

        // A connection never changes the keys the pairing agreed on.
        var other = studio
        other.name = "Studio 2"
        other.signingKey = P256.Signing.PrivateKey().publicKey.x963Representation
        await #expect(throws: ServiceError.self) { try await macs.updateKnownMac(other) }
        other.signingKey = studio.signingKey
        other.fingerprint = DeviceFingerprint(spki: Data("another".utf8))
        async let changed = macs.knownMacs(after: list.sequence, waiting: .seconds(10))
        try await macs.updateKnownMac(other)
        studio.name = "Studio 2"
        #expect(try await changed.macs == [studio])

        // The next osmatesd has the same.
        let next = self.macs()
        #expect(try await next.knownMacs(after: nil, waiting: .zero).macs == [studio])
        #expect(try await next.forgetKnownMac("Studio 2") == studio.reference)
        #expect(store.book.withLock { $0.macs }.isEmpty)
        await #expect(throws: ServiceError.self) { try await next.forgetKnownMac("Studio 2") }
    }

    @Test func whatCannotBeSavedIsNotShownAsKept() async throws {
        let macs = macs()
        store.isBroken.withLock { $0 = true }
        await #expect(throws: ServiceError.self) { try await macs.addKnownMac(Self.mac()) }
        #expect(try await macs.knownMacs(after: nil, waiting: .zero).macs.isEmpty)
    }

    @Test func aMacWithAWrongKeyOrNoAddressIsRefused() async throws {
        let macs = macs()
        var wrong = Self.mac()
        wrong.signingKey = Self.mac().signingKey
        var nowhere = Self.mac()
        nowhere.addresses = []
        var crowded = Self.mac()
        crowded.addresses = Array(repeating: crowded.addresses[0], count: KnownMac.mostAddresses + 1)
        for mac in [wrong, nowhere, crowded] {
            await #expect(throws: ServiceError.self) { try await macs.addKnownMac(mac) }
        }
    }

    // The keys stay the same for every Mac. One without a password gets its confirmation key once it has one.
    @Test func pairingMakesTheKeysOnce() async throws {
        maker.hasPassword.withLock { $0 = false }
        let macs = macs()
        await #expect(throws: ServiceError.self) { try await macs.macDeviceKeys() }
        for _ in 1...2 { _ = try? await macs.connect(.pair(address: "studio.local"), client: nil) }
        let without = try await macs.macDeviceKeys()
        #expect(without.confirmation == nil)
        maker.hasPassword.withLock { $0 = true }
        for _ in 1...2 { _ = try? await macs.connect(.pair(address: "studio.local"), client: nil) }
        let with = try await macs.macDeviceKeys()
        #expect(with.answer == without.answer && with.confirmation != nil)
        let shown = dials.withLock { $0 }
        #expect(shown.count == 4 && shown.last == .pair(address: "studio.local", with.publicKeys, model: "Mac16,10"))
        #expect(shown.first == .pair(address: "studio.local", without.publicKeys, model: "Mac16,10"))
    }

    @Test func aScreenIsOnlyAPathOfTheDocumentAndAnAgentNeedsItsProgram() async throws {
        let macs = macs()
        try await macs.addKnownMac(Self.mac())
        for path in ["/mcp", "", "/v1/" + String(repeating: "a", count: KnownMacDial.longestPath)] {
            await #expect(throws: ServiceError.self) {
                try await macs.connect(.screen(mac: "Studio", path: path), client: nil)
            }
        }
        await #expect(throws: ServiceError.self) { try await macs.connect(.agent(mac: "Studio"), client: nil) }
        #expect(dials.withLock { $0 }.isEmpty)
    }

    @Test func aRefusalOfAMoveIsItsAnswerAndNoConnectionIsTemporary() async throws {
        let studio = Self.mac()
        let arrival = MachineArrival(machine: VirtualMachineID().description, store: "s", volume: nil)
        let refused = macs(answering: .answered(.failed(Explanation(problem: "The disk is full."))))
        try await refused.addKnownMac(studio)
        let refusal = await #expect(throws: ServiceFailure.self) {
            try await refused.ask(studio.id.rawValue, toTake: arrival, key: UUID())
        }
        #expect(refusal?.explanation.problem == "The disk is full." && refusal?.explanation.kind != .temporary)
        let away = macs(answering: .failed("Nobody answers."))
        let silence = await #expect(throws: ServiceFailure.self) {
            try await away.arrival("job", on: studio.id.rawValue)
        }
        #expect(silence?.explanation.kind == .temporary)
    }

    // osmates-remoted ends its connections to a Mac its state no longer has.
    @Test func theHelperHearsWhichMacsAreKnown() async throws {
        let macs = macs()
        let remote = RemoteSessions(
            store: FakeRemoteStore(settings: RemoteSettings()), access: AgentWorld().access,
            launcher: FakeRemoteHelperLauncher(), timing: RemoteSessions.Timing(poll: .milliseconds(5)),
            knownMacs: macs)
        let first = try await remote.helperState(after: nil, waiting: .zero)
        #expect(first.knownMacs.isEmpty)
        let studio = Self.mac()
        async let added = remote.helperState(after: first.sequence, waiting: .seconds(30))
        try await macs.addKnownMac(studio)
        let second = try await added
        #expect(second.knownMacs == [studio.id] && !second.needsHelper)
        async let forgotten = remote.helperState(after: second.sequence, waiting: .seconds(30))
        _ = try await macs.forgetKnownMac("Studio")
        #expect(try await forgotten.knownMacs.isEmpty)
    }
}
