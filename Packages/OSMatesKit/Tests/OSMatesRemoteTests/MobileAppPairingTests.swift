import CryptoKit
import Foundation
import OSMatesDomain
import OSMatesExpectations
import OSMatesMCP
import OSMatesMobileApplication
import OSMatesMobileClient
import OSMatesMobileDevice
import OSMatesMobileDomain
import OSMatesMobileKeys
import OSMatesRemoteAPI
import OSMatesRemoteProtocol
import OSMatesTesting
import Testing

@testable import OSMatesApplication
@testable import OSMatesRemote

// The iPhone app's own client against this Mac's listener over TLS, with osmatesd's half in this process, the state its
// helper reads included, and every key in memory.
@Suite(.timeLimit(.minutes(1))) struct MobileAppPairingTests {
    static let agent = UserAgent(appVersion: "0.9.0", model: "iPhone18,1", system: "iOS 27.1")
    static let phone = DeviceDescription(name: "Lan's iPhone", kind: .iPhone, model: "iPhone18,1")

    // The listener follows osmatesd's state as osmates-remoted does.
    final class Mac: Sendable {
        let world: DeviceWorld
        let remote: RemoteSessions
        let listener: RemoteAPIListener
        private let following: Task<Void, Never>

        init(
            rules: [String: OperationRule] = OperationRule.all, world: DeviceWorld = DeviceWorld(),
            calls given: DeviceCalls? = nil, agents: (any DeviceMCPEndpoint)? = nil
        ) async throws {
            let library = MachineLibrary.fake()
            let remote = RemoteSessions(
                store: FakeRemoteStore(settings: RemoteSettings(network: true)),
                access: AgentAccess(
                    store: FakePermissionStore(), identities: FakeCodeIdentity(), processes: FakeProcessMonitor(),
                    presenter: FakeApprovalPresenter(), files: FakeHostFileSystem(), library: library,
                    commandLineIdentifier: FakeCodeIdentity.commandLineIdentifier),
                launcher: FakeRemoteHelperLauncher(),
                timing: RemoteSessions.Timing(
                    poll: .milliseconds(5), wakePause: .zero),
                api: world.access)
            await remote.helperConnected()
            let first = try await remote.helperHello(RemoteHelperHello(fingerprint: nil))
            let calls = given ?? world.calls
            let events = RemoteEvents(service: calls)
            let listener = try await RemoteAPIListener(
                port: 0, identity: try DeviceIdentity.inMemory(), state: first,
                service: calls,
                api: RemoteAPI(
                    service: calls, operations: RemoteOperations(service: calls, events: events), rules: rules,
                    agents: agents), events: events)
            try await remote.reportNetwork(.listening)
            self.world = world
            self.remote = remote
            self.listener = listener
            following = Task {
                var sequence = first.sequence
                while let state = try? await remote.helperState(after: sequence, waiting: .seconds(20)) {
                    sequence = state.sequence
                    listener.update(state)
                }
            }
        }

        var address: MacAddress { MacAddress(host: "127.0.0.1", port: listener.port) }

        func isServing() async throws {
            try await eventually(timeout: .seconds(10)) { try await world.access.listenerState().macID != nil }
        }

        // Once the listener lets the device's key in too.
        func open(_ method: DevicePairingMethod) async throws -> PairedDevicesStatus {
            try await isServing()
            let status = try await world.access.openDeviceWindow(method)
            try await eventually(timeout: .seconds(10)) {
                listener.connections.admits(DeviceTLSKey.random().fingerprint)
            }
            return status
        }

        func question() async throws -> PairedDevicesStatus.Question? {
            try await world.access.pairedDevicesStatus(after: nil, waiting: .zero).question
        }

        func close() async {
            following.cancel()
            await following.value
            await listener.close()
            await remote.helperEnded()
        }
    }

    let mac: Mac
    let keys: MemoryKeys

    init() async throws {
        // Removing this device needs no confirmation today. One is asked for here, so that the app signs one.
        let strict = [
            Operations.RemoveDevice.id: OperationRule(risk: .confirm, callers: [.device], isRepeatSafe: true)
        ]
        mac = try await Mac(rules: OperationRule.all.merging(strict) { $1 })
        keys = try MemoryKeys()
    }

    var client: PairingClient { PairingClient(keys: keys, agent: Self.agent) }
    var connector: MacConnector { MacConnector(keys: keys, agent: Self.agent) }

    // As the camera reads it. The code's addresses are the network's, which this test doesn't have.
    func scan() async throws -> ScannedCode {
        let link = try #require(try await mac.open(.scan).window?.link)
        var code = try client.code(in: link.text)
        #expect(code.name == "Studio")
        #expect(
            code.addresses.map(\.text) == ["studio.local:\(mac.listener.port)", "192.168.1.20:\(mac.listener.port)"])
        code.addresses = [mac.address]
        return code
    }

    func pair(_ target: PairingTarget, isFirst: Bool = true) async throws -> OSMatesMobileDomain.PairedMac {
        let conversation = try await client.ask(target, as: Self.phone, isFirst: isFirst)
        defer { conversation.close() }
        let question = try #require(try await mac.question())
        #expect(question.digits == conversation.digits && question.name == Self.phone.name)
        let answer = Task { try await conversation.allowed() }
        _ = try await mac.world.access.answerDevicePairing(question.id, allow: true)
        return try await answer.value
    }

    func devices() async throws -> [PairedDevice] {
        try await mac.world.access.pairedDevicesStatus(after: nil, waiting: .zero).devices
    }

    @Test(arguments: [DevicePairingMethod.scan, .compare])
    func theAppPairsReadsTheMacIsRemovedAndPairsAgain(_ method: DevicePairingMethod) async throws {
        func target() async throws -> PairingTarget {
            if method == .scan { return .code(try await scan()) }
            _ = try await mac.open(.compare)
            return .address(mac.address)
        }

        let paired = try await pair(try await target())
        let device = try #require(try await devices().first)
        let thumbprint = try await keys.tls().publicKey.thumbprint
        #expect(device.id.rawValue == thumbprint)
        #expect(device.keys.answer == JWK(keys.answer.publicKey))
        #expect(device.keys.confirmation == keys.confirmation.map { JWK($0.publicKey) })
        #expect(paired.id == mac.world.keys.keys.macID && paired.name == "Studio")

        let connection = try await connector.connect(to: paired)
        #expect(connection.details.name == "Studio" && connection.details.appVersion == "0.9.0")
        try await eventually(timeout: .seconds(10)) {
            let device = try await devices().first
            return device?.appVersion == "0.9.0" && device?.systemVersion == "iOS 27.1" && device?.lastUsedAt != nil
        }
        #expect(try await connection.link.machines().isEmpty)

        _ = try await mac.world.access.removePairedDevice(device.id)
        try await eventually(timeout: .seconds(10)) {
            do {
                _ = try await connector.connect(to: paired)
                return false
            } catch { return error as? MacFailure == .removed }
        }
        connection.link.close()
        #expect(try await devices().isEmpty)

        let again = try await pair(try await target(), isFirst: false)
        #expect(again.id == paired.id && again.pin == paired.pin)
        try await connector.connect(to: again).link.close()
        await mac.close()
    }

    @Test func theAppTakesItselfOffTheMac() async throws {
        let paired = try await pair(.code(try await scan()))
        let connection = try await connector.connect(to: paired)
        try await connection.link.removeThisDevice()
        connection.link.close()

        #expect(try await devices().isEmpty)
        #expect(
            mac.world.audit.calls.last { $0.call.op == Operations.RemoveDevice.id }?.call.detail["confirmed"]
                == AuditValue(true))
        await #expect(throws: MacFailure.removed) { _ = try await connector.connect(to: paired) }
        await mac.close()
    }

    @Test func theMacsNoReachesTheApp() async throws {
        let conversation = try await client.ask(.code(try await scan()), as: Self.phone, isFirst: true)
        defer { conversation.close() }
        let question = try #require(try await mac.question())
        let answer = Task { try await conversation.allowed() }
        _ = try await mac.world.access.answerDevicePairing(question.id, allow: false)

        await #expect(throws: PairingFailure.refused) { _ = try await answer.value }
        #expect(try await devices().isEmpty)
        await mac.close()
    }

    @Test func theAppsCancelTakesTheQuestionAway() async throws {
        let conversation = try await client.ask(.code(try await scan()), as: Self.phone, isFirst: true)
        await conversation.cancel()
        conversation.close()

        #expect(try await mac.question() == nil)
        await mac.close()
    }

    @Test func aCodeOfAnEarlierWindowIsOutOfDate() async throws {
        let code = try await scan()
        _ = try await mac.open(.scan)

        await #expect(throws: PairingFailure.codeOutOfDate) {
            _ = try await client.ask(.code(code), as: Self.phone, isFirst: true)
        }
        await mac.close()
    }

    @Test func withoutAWindowAStrangerGetsNoAnswer() async throws {
        try await mac.isServing()

        await #expect(throws: PairingFailure.self) {
            _ = try await client.ask(.address(mac.address), as: Self.phone, isFirst: true)
        }
        #expect(try await mac.question() == nil)
        await mac.close()
    }
}
