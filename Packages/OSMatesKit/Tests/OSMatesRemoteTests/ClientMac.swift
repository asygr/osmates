import CryptoKit
import Foundation
import OSMatesDomain
import OSMatesExpectations
import OSMatesMCP
import OSMatesMobileClient
import OSMatesMobileDevice
import OSMatesMobileKeys
import OSMatesPlatform
import OSMatesRemoteProtocol
import OSMatesTesting

@testable import OSMatesApplication
@testable import OSMatesMacClient
@testable import OSMatesRemote

// A second Mac in this process: osmatesd's list of Macs, osmates-remoted's dials and the app's client, with every key in
// memory.
final class ClientMac: KnownMacService, KnownMacConnector {
    static let agent = UserAgent(appVersion: "0.9.0", model: "Mac16,10", system: "macOS 27.0")

    final class Store: KnownMacStore {
        let state = Shared<(book: KnownMacBook, keys: MacDeviceKeys?)>((KnownMacBook(), nil))

        func knownMacs() throws -> KnownMacBook { state.withLock { $0.book } }
        func save(_ book: KnownMacBook) throws { state.withLock { $0.book = book } }
        func deviceKeys() throws -> MacDeviceKeys? { state.withLock { $0.keys } }
        func save(_ keys: MacDeviceKeys) throws { state.withLock { $0.keys = keys } }
    }

    // A Secure Enclave wouldn't be there on every machine that runs the tests.
    struct Maker: MacDeviceKeyMaker {
        let keys: MemoryKeys

        func makeAnswerKey() throws -> MacDeviceKeys.Key { Self.key(keys.answer) }
        func makeConfirmationKey() throws -> MacDeviceKeys.Key? { keys.confirmation.map(Self.key) }

        private static func key(_ key: P256.Signing.PrivateKey) -> MacDeviceKeys.Key {
            .init(wrapped: key.rawRepresentation, publicKey: key.publicKey.x963Representation)
        }
    }

    let keys: MemoryKeys
    let store: Store
    let macs: KnownMacs
    let remote: RemoteSessions
    private let following: Task<Void, Never>

    init(store: Store = Store(), keys: MemoryKeys? = nil) async throws {
        let keys = try keys ?? MemoryKeys()
        let macs = KnownMacs(
            store: store, maker: Maker(keys: keys), model: "Mac16,10",
            timing: .init(poll: .milliseconds(5), arrival: .seconds(1)))
        let remote = RemoteSessions(
            store: FakeRemoteStore(settings: RemoteSettings()),
            access: AgentAccess(
                store: FakePermissionStore(), identities: FakeCodeIdentity(), processes: FakeProcessMonitor(),
                presenter: FakeApprovalPresenter(), files: FakeHostFileSystem(), library: .fake(),
                commandLineIdentifier: FakeCodeIdentity.commandLineIdentifier),
            launcher: FakeRemoteHelperLauncher(),
            timing: RemoteSessions.Timing(poll: .milliseconds(5), wakePause: .zero), knownMacs: macs)
        macs.dial { dial, limit in await remote.dial(dial, within: limit) }
        await remote.helperConnected()
        let first = try await remote.helperHello(RemoteHelperHello(fingerprint: nil))
        let dialing = MacDialing(
            relay: MacRelay(identity: try await keys.tls(), agent: Self.agent), name: "MacBook",
            lines: { LineSocket($0, limit: $1) }, screen: { SocketPairs.screen($0) },
            answer: { id, outcome, socket in
                // XPC hands osmatesd a descriptor of its own.
                let own = socket.map { FileHandle(fileDescriptor: dup($0.fileDescriptor), closeOnDealloc: true) }
                try await remote.dialed(id, outcome, socket: own)
            })
        (self.keys, self.store, self.macs, self.remote) = (keys, store, macs, remote)
        following = Task {
            var sequence = first.sequence
            var taken: Set<RemoteDialID> = []
            await withTaskGroup(of: Void.self) { group in
                while !Task.isCancelled,
                    let state = try? await remote.helperState(after: sequence, waiting: .seconds(20))
                {
                    sequence = state.sequence
                    for dial in state.dials where taken.insert(dial.id).inserted {
                        guard case .known(let known) = dial.route else { continue }
                        group.addTask { await dialing.dial(dial, known) }
                    }
                }
                group.cancelAll()
            }
        }
    }

    // osmatesd ended and another one took over.
    func restarted() async throws -> ClientMac {
        await close()
        return try await ClientMac(store: store, keys: keys)
    }

    func close() async {
        following.cancel()
        await remote.helperEnded()
    }

    static let program = AgentClient(
        key: "com.example.agent", kind: .team, name: "Example Agent", organization: "Example Inc.")

    func connect(_ dial: KnownMacRequest.Dial) async throws -> FileHandle {
        try await macs.connect(dial, client: Self.program).socket
    }

    func knownMacs(after sequence: UInt64?, waiting wait: Duration) async throws -> KnownMacList {
        try await macs.knownMacs(after: sequence, waiting: wait)
    }
    func addKnownMac(_ mac: KnownMac) async throws { try await macs.addKnownMac(mac) }
    func updateKnownMac(_ mac: KnownMac) async throws { try await macs.updateKnownMac(mac) }
    func forgetKnownMac(_ name: String) async throws -> DeviceReference { try await macs.forgetKnownMac(name) }
    func macDeviceKeys() async throws -> MacDeviceKeys { try await macs.macDeviceKeys() }

    var connector: RelayConnector {
        RelayConnector(
            macs: self, keys: keys, agent: Self.agent, lines: { LineSocket($0, limit: $1) },
            screen: { SocketPairs.screen($0) })
    }

    var pairing: RelayedPairing { RelayedPairing(macs: self) { LineSocket($0, limit: $1) } }
}
