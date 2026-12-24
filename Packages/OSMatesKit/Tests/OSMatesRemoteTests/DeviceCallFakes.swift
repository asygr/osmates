import Crypto
import Foundation
import OSMatesDomain
import OSMatesExpectations
import OSMatesPlatform
import OSMatesTesting
import Testing

@testable import OSMatesApplication
@testable import OSMatesRemote

// An osmatesd that has one word for every request and no answer to any other call.
struct FixedCalls: DeviceCallService {
    var admission = DeviceAdmission.refused(.turnedOff)
    let calls = Shared<[DeviceCall]>([])

    func answer(_ call: DeviceCall) async throws -> DeviceReply {
        calls.withLock { $0.append(call) }
        if case .begin = call { return .admission(admission) }
        return .refused(.turnedOff)
    }
}

// osmatesd's own half in this process, over a store and keys in memory.
struct DeviceWorld: Sendable {
    let store: FakePairedDeviceStore
    let keys = FakeMacRemoteKeyStore()
    let audit = FakeAuditRecorder()
    let access: DeviceAccess
    let questions = Shared(0)

    init(_ devices: [PairedDevice] = [], now: @escaping @Sendable () -> Date = { .now }) {
        store = FakePairedDeviceStore(PairedDeviceBook(devices: devices))
        access = DeviceAccess(
            store: store, keys: keys, audit: audit, surroundings: .studio,
            timing: DeviceAccess.Timing(poll: .milliseconds(5)), now: now,
            presentQuestion: { [questions] in questions.withLock { $0 += 1 } })
    }

    // With a library of no machines.
    var calls: DeviceCalls {
        let supervisor = VirtualMachineSupervisor(
            networks: FakeNetworkProvider(), launcher: FakeWorkerLauncher(), library: .fake(),
            hostNetwork: FakeHostNetwork(), processes: FakeProcessMonitor(), processIdentifier: 1, version: "1")
        let jobs = JobQueue(service: supervisor, output: FakeJobOutputStore(), host: FakeHostFileSystem())
        return DeviceCalls(
            access: access,
            machines: DeviceMachines(
                service: supervisor, jobs: jobs, audit: FakeAuditService(entries: []), host: .fake),
            events: DeviceEventLog())
    }

    static func device(
        _ key: P256.Signing.PublicKey = P256.Signing.PrivateKey().publicKey, name: String = "Phone",
        kind: PairedDevice.Kind = .iPhone, confirmation: P256.Signing.PublicKey? = nil
    ) -> PairedDevice {
        let tls = DeviceTLSKey(key)
        return PairedDevice(
            id: tls.id, name: name, kind: kind, fingerprint: tls.fingerprint,
            keys: PairedDeviceKeys(
                answer: JWK(P256.Signing.PrivateKey().publicKey), confirmation: confirmation.map { JWK($0) }),
            pairedAt: .now)
    }
}

// A Mac whose osmatesd knows `identities`, with screens and terminals that open for a request it admitted and for no
// other.
struct ScreenWorld: DeviceCallService, DeviceScreenOpener, DeviceTerminalOpener {
    let devices: DeviceWorld
    let views = FakeRemoteViewOpener()
    // The machines' ends of terminals, and which of them are over.
    let shells = Shared<[any HostStream]>([])
    let ended = Shared<[UUID]>([])
    // Runs once a screen has opened, before the listener has it.
    var opened: @Sendable () -> Void = {}

    init(_ identities: [DeviceIdentity]) {
        devices = DeviceWorld(
            identities.compactMap { DeviceTLSKey(spki: $0.spki) }.map { key in
                PairedDevice(
                    id: key.id, name: "Phone", kind: .iPhone, fingerprint: key.fingerprint,
                    keys: PairedDeviceKeys(answer: JWK(P256.Signing.PrivateKey().publicKey)), pairedAt: .now)
            })
    }

    func answer(_ call: DeviceCall) async throws -> DeviceReply {
        if case .terminalClosed(let id) = call {
            ended.withLock { $0.append(id) }
            return .done
        }
        return try await devices.access.answer(call)
    }

    func openTerminal(in machine: String, key: String, run: UUID) async throws -> (DeviceReply, FileHandle?) {
        _ = try await devices.access.take("openTerminal", of: machine, run: run)
        let (sshd, helper) = try SocketPairs.make()
        shells.withLock { $0.append(sshd) }
        return (.terminal(DeviceTerminal(id: UUID(), userName: "me", hostName: machine, hostKeys: [])), helper)
    }

    func openScreen(of machine: String, run: UUID) async throws -> FileHandle {
        defer { opened() }
        guard case .viewer = try await answer(.screen(machine: machine, run: run)) else {
            throw ServiceError.deviceNotAllowed("no request of its own is under way for this screen")
        }
        return try await views.openScreen(of: machine, run: run)
    }

    static func state(
        _ devices: [DeviceIdentity], removed: [DeviceIdentity] = [], sequence: UInt64 = 1
    ) -> RemoteHelperState {
        RemoteHelperState(
            sequence: sequence, settings: RemoteSettings(network: true),
            api: DeviceListenerState(
                macID: "mac", devices: devices.map(RemoteAPIListenerTests.device), removed: removed.map(\.fingerprint)))
    }

    // The helper says that it serves without waiting for the answer, and before it osmatesd admits nothing.
    func isServing() async throws {
        try await eventually { try await devices.access.listenerState().macID != nil }
    }
}

extension DeviceTLSKey {
    static func random() -> DeviceTLSKey { DeviceTLSKey(P256.Signing.PrivateKey().publicKey) }
}

extension DeviceAccess {
    func serve() async throws {
        _ = try await answer(.serving(DeviceListenerReport(key: .random(), port: 7341)))
    }

    // The ID of an admitted request.
    func run(_ operation: String, of machine: String, by device: RemoteDeviceID) async throws -> UUID {
        let request = DeviceRequest(
            device: device, address: "192.168.1.30", operation: operation, method: "POST",
            target: "/v1/machines/\(machine)/views", machine: machine, isAudited: true)
        guard case .admission(.run(let id)) = try await answer(.begin(request)) else {
            throw ServiceError.invalidInput("not admitted")
        }
        return id
    }
}
