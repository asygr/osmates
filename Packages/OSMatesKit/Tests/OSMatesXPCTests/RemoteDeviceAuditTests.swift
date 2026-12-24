import CryptoKit
import Foundation
import OSMatesApplication
import OSMatesContracts
import OSMatesDomain
import OSMatesTesting
import Testing

@testable import OSMatesXPC

// What the trail says of the devices that are the person here (ADR-0098 points 2 and 3, ADR-0279).
@Suite(.timeLimit(.minutes(1))) struct RemoteDeviceAuditTests {
    static let laptop = PairedDevice(
        id: DeviceTLSKey(P256.Signing.PrivateKey().publicKey).id, name: "Laptop", kind: .mac,
        fingerprint: DeviceFingerprint(spki: Data("laptop".utf8)),
        keys: PairedDeviceKeys(answer: JWK(P256.Signing.PrivateKey().publicKey)),
        pairedAt: Date(timeIntervalSince1970: 0))
    let processes = FakeProcessMonitor()
    let files = FakeHostFileSystem()
    let recorder = FakeAuditRecorder()
    let access: AgentAccess
    let supervisor: VirtualMachineSupervisor
    let queue: JobQueue
    let remote: RemoteSessions
    let views = FakeRemoteViewHosting()

    init() {
        let library = MachineLibrary.fake(store: FakeMachineStore())
        access = AgentAccess(
            store: FakePermissionStore(), identities: FakeCodeIdentity(), processes: processes,
            presenter: FakeApprovalPresenter(), files: files, library: library,
            commandLineIdentifier: FakeCodeIdentity.commandLineIdentifier)
        let supervisor = VirtualMachineSupervisor(
            networks: FakeNetworkProvider(), launcher: FakeWorkerLauncher(), library: library,
            hostNetwork: FakeHostNetwork(), processes: processes, access: access, processIdentifier: 1, version: "1")
        self.supervisor = supervisor
        queue = JobQueue(service: supervisor, output: FakeJobOutputStore(), host: files)
        remote = RemoteSessions(
            store: FakeRemoteStore(settings: RemoteSettings(network: true)), access: access,
            launcher: FakeRemoteHelperLauncher(), sessionEnded: { await supervisor.agentSessionEnded($0) },
            api: DeviceAccess(
                store: FakePairedDeviceStore(PairedDeviceBook(devices: [Self.laptop])), keys: FakeMacRemoteKeyStore(),
                audit: recorder, surroundings: .studio))
    }

    func router(deviceCalls: (any DeviceCallService)? = nil) -> Router {
        let (access, supervisor, queue, files, remote) = (access, supervisor, queue, files, remote)
        let router = Router(
            person: DaemonListener.Services(
                service: supervisor, jobs: queue, access: PersonAccess(access, machines: supervisor),
                sessions: supervisor),
            coordinator: supervisor,
            openAgentSession: { _ in throw ServiceError.invalidInput("no process opens a session here") },
            networkObject: { _ in nil }, build: MessageEnvelope.testBuild, host: FakeUpdateHost(),
            restart: Restart(exit: {}), audit: recorder,
            remote: DaemonListener.Remote(
                service: remote, helper: remote, devices: remote, deviceHelper: remote,
                clientAbove: { _ in nil },
                open: { hello in
                    let (session, info, attachment) = try await remote.open(hello)
                    let gate = AgentGate(
                        session: session, supervisor: supervisor, queue: queue, access: access, files: files)
                    return (
                        DaemonListener.Services(
                            service: gate, jobs: gate, access: gate, sessions: gate, session: session),
                        info, { await remote.attachmentEnded(attachment) }
                    )
                },
                helperConnected: { await remote.helperConnected() }, helperEnded: { await remote.helperEnded() },
                views: views, deviceCalls: deviceCalls))
        access.whenSessionEnds { await router.agentSessionEnded($0) }
        return router
    }

    func send(_ request: DaemonRequest, from peer: Peer, router: Router) async -> DaemonReply {
        await router.respond(to: .success((request, nil)), from: peer, isFirst: peer.receive()).0
    }

    var sessions: [(AuditActor, Bool, [String: AuditValue])] {
        recorder.entries.compactMap { entry in
            if case .session(let actor, let opened, let detail) = entry { (actor, opened, detail) } else { nil }
        }
    }

    @Test func sessionRecordsCarryTransportConnectionAndAddress() async throws {
        let router = router()
        let hello = RemoteAgentHello(
            credential: .device(
                Self.laptop.id,
                DeviceMCPHello(
                    client: AgentClient(key: "cdhash:ab", kind: .adHoc, name: "agent"), profile: .operator)),
            era: .modern, address: "192.168.1.20:52160")
        let opened = await send(
            .openRemoteAgentSession(hello), from: Peer(role: .remote, sessions: supervisor), router: router)
        guard case .remoteAgentSession(let info) = opened else {
            Issue.record("\(opened)")
            return
        }
        let record = try #require(sessions.first)
        #expect(record.0.session == AgentSessionID.remote(info.id).description && record.0.client == "agent on Laptop")
        #expect(record.2["transport"] == "device" && record.2["listener"] == "device" && record.2["era"] == "modern")
        #expect(record.2["mac"] == AuditValue(Self.laptop.id.rawValue) && record.2["macName"] == "Laptop")
        #expect(record.2["fingerprint"] == AuditValue(Self.laptop.fingerprint.hex))
        #expect(record.2["address"] == "192.168.1.20:52160" && record.2["profile"] == "operator")
    }

    // One that osmatesd admits as `run`, for the iPhone's one request.
    private struct OneScreen: DeviceCallService {
        let run: UUID
        let device: DeviceReference

        func answer(_ call: DeviceCall) async throws -> DeviceReply {
            call == .screen(machine: "dev", run: run) ? .viewer(device) : .refused(.notAdmitted)
        }
    }

    @Test func aScreenOpensForAnAdmittedRequestAndForTheHelperAlone() async throws {
        let run = UUID()
        let iPhone = DeviceReference(
            id: DeviceTLSKey(P256.Signing.PrivateKey().publicKey).id, name: "Lan's iPhone",
            fingerprint: DeviceFingerprint(spki: Data("iPhone".utf8)))
        let router = router(deviceCalls: OneScreen(run: run, device: iPhone))
        let helper = Peer(role: .remote, sessions: supervisor)
        let (opened, attachment) = await router.respond(
            to: .success((.openDeviceScreen(machine: "dev", run: run), nil)), from: helper, isFirst: helper.receive())
        guard case .remoteView = opened else {
            Issue.record("\(opened)")
            return
        }
        #expect(attachment != nil, "the worker's socket")
        #expect(views.opened.map(\.0) == ["dev"] && views.opened.map(\.1) == [iPhone])
        #expect(recorder.calls.isEmpty, "the device's request is in the trail already")

        for (request, peer) in [
            (DaemonRequest.openDeviceScreen(machine: "dev", run: UUID()), helper),
            (.openDeviceScreen(machine: "build-01", run: run), helper),
            (.openDeviceScreen(machine: "dev", run: run), Peer(role: .app, sessions: supervisor)),
        ] {
            guard case .failure = await send(request, from: peer, router: router) else {
                Issue.record("\(request.caseName) from \(peer.role)")
                continue
            }
        }
        #expect(views.opened.count == 1)
    }

    @Test func anUnpairingIsRecordedByNameAndKey() async throws {
        let gone = await send(.unpairDevice("Laptop"), from: Peer(role: .app, sessions: supervisor), router: router())
        guard case .deviceReference = gone else {
            Issue.record("\(gone)")
            return
        }
        #expect(recorder.calls.last?.call.detail == ["mac": "Laptop"])
        #expect(
            recorder.entries.compactMap { entry -> [String: AuditValue]? in
                if case .result(_, _, let detail) = entry { detail } else { nil }
            }.last?["fingerprint"] == AuditValue(Self.laptop.fingerprint.hex))
    }
}
