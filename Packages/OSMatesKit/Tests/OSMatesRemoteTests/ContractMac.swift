import Crypto
import Foundation
import HTTPTypes
import Hummingbird
import NIOCore
import NIOEmbedded
import OSMatesDomain
import OSMatesExpectations
import OSMatesRemoteAPI
import OSMatesRemoteProtocol
import OSMatesTesting
import OpenAPIRuntime
import Testing

@testable import OSMatesApplication
@testable import OSMatesRemote

// osmatesd's own use cases over a library and workers in memory, behind the helper's handlers, for a paired iPhone.
struct ContractMac: Sendable {
    let store = FakeMachineStore()
    let launcher: AnsweringLauncher
    let processes = FakeProcessMonitor()
    let supervisor: VirtualMachineSupervisor
    let jobs: JobQueue
    let events = DeviceEventLog()
    let audit: FakeAuditService
    let devices: DeviceWorld
    let phone: PairedDevice
    let machines: DeviceMachines
    let calls: DeviceCalls
    let client: Client

    init(
        shutDownTimeout: Duration = .seconds(30), trail: [AuditRecord] = [], recorded: RecordedSession? = nil
    ) async throws {
        audit = FakeAuditService(
            entries: try trail.enumerated().map { index, record in
                AuditEntry(
                    file: "a.jsonl", line: index,
                    text: String(decoding: try JSONEncoder().encode(record), as: UTF8.self))
            }, pageSize: 3)
        let launcher = AnsweringLauncher(store: store)
        let supervisor = VirtualMachineSupervisor(
            networks: FakeNetworkProvider(), launcher: launcher, library: .fake(store: store),
            hostNetwork: FakeHostNetwork(), processes: processes, processIdentifier: 1, version: "1")
        launcher.supervisor.withLock { $0 = supervisor }
        // As a guest's own shutdown ends: its worker says so and exits.
        jobs = JobQueue(
            service: supervisor, output: FakeJobOutputStore(), host: FakeHostFileSystem(), startTimeout: .seconds(20),
            shutDownTimeout: shutDownTimeout, askToShutDown: { try await launcher.askToShutDown($0) })
        let confirmation = P256.Signing.PrivateKey()
        phone = DeviceWorld.device(confirmation: confirmation.publicKey)
        devices = DeviceWorld([phone])
        machines = DeviceMachines(
            service: supervisor, jobs: jobs, audit: recorded?.reader ?? audit, host: .fake, recordings: recorded?.store)
        calls = DeviceCalls(access: devices.access, machines: machines, events: events)
        try await devices.access.serve()
        let events = events
        await supervisor.notify(with: events)
        await jobs.follow { events.note($0) }

        let clock = Shared(ContinuousClock.now)
        let api = try RemoteAPI(
            service: calls,
            // A test asks faster than a person: a second goes by with each request.
            rates: RemoteRequestRates(clock: {
                clock.withLock {
                    $0 += .seconds(1)
                    return $0
                }
            }))
        guard case .mac(let mac) = try await calls.answer(.mac(nil)) else { throw DeviceRefusalReason.turnedOff }
        client = Client(
            serverURL: try Servers.Server1.url(), transport: InProcessTransport(api: api, device: phone),
            middlewares: [
                HeaderFieldMiddleware(), ProblemMiddleware(),
                ConfirmationMiddleware(macID: mac.id, keyID: confirmation.publicKey.thumbprint) {
                    try confirmation.signature(for: $0).rawRepresentation
                },
            ])
        self.launcher = launcher
        self.supervisor = supervisor
    }

    func make(_ name: String) async throws -> VirtualMachineID {
        let id = try await supervisor.createMachine(
            MachineRequest(name: name, image: "debian-13", cpuCount: 2, memorySize: 2 << 30, diskSize: 8 << 30)
        ).id
        await store.setSpace(MachineSpace(bundle: SpaceUsage(logical: 8 << 30, allocated: 1 << 30)), of: id)
        return id
    }

    func start(_ id: VirtualMachineID) async throws {
        _ = try await supervisor.startMachine(named: id.description, options: StartOptions(opensWindow: false))
        try await eventually {
            try await supervisor.virtualMachines().first { $0.id == id }?.state == .running
        }
    }
}

// Workers that check in as soon as they are launched, and guests that do as they are told.
final class AnsweringLauncher: WorkerLauncher {
    let supervisor = Shared<VirtualMachineSupervisor?>(nil)
    // A guest that shows a question instead of turning off, as one with unsaved work does.
    let ignoresShutDown = Shared(false)
    let controls = Shared<[VirtualMachineID: FakeMachineControl]>([:])
    private let workers = Shared<(next: Int32, running: [Int32: VirtualMachineID])>((100, [:]))
    private let store: FakeMachineStore

    init(store: FakeMachineStore) {
        self.store = store
    }

    func launch(_ id: VirtualMachineID) async throws -> Int32 {
        let worker = workers.withLock { workers in
            workers.next += 1
            workers.running[workers.next] = id
            return workers.next
        }
        let control = FakeMachineControl()
        let store = store
        controls.withLock { $0[id] = control }
        control.onStop = { [self] in end(id, worker, WorkerReport(.stopped, worker: worker)) }
        control.onPowerOff = { [self] in end(id, worker, WorkerReport(.stopped, worker: worker)) }
        control.onSuspend = { [self] in
            let suspension = Suspension(
                savedAt: .now, hostBuild: "26A434", bytes: 1 << 30, flushed: true, networkPath: .direct,
                discController: false)
            end(id, worker, WorkerReport(.suspended, worker: worker, suspension: suspension)) {
                await store.suspend(id, suspension)
            }
            return suspension
        }
        Task {
            guard let supervisor = supervisor.withLock({ $0 }) else { return }
            _ = try await supervisor.checkIn(id, worker: worker, control: control)
            try await supervisor.report(WorkerReport(.running, worker: worker), for: id)
            try await supervisor.record(.suspendable(true), for: id)
        }
        return worker
    }

    // As the supervisor's own request does, it takes the machine from a restart that isn't the one asking.
    func askToShutDown(_ id: VirtualMachineID) async throws {
        await supervisor.withLock({ $0 })?.cancelGuestRestart(id)
        guard !ignoresShutDown.withLock({ $0 }),
            let worker = workers.withLock({ $0.running.first { $0.value == id }?.key })
        else { return }
        end(id, worker, WorkerReport(.stopped, worker: worker))
    }

    private func end(
        _ id: VirtualMachineID, _ worker: Int32, _ report: WorkerReport,
        after saving: @escaping @Sendable () async -> Void = {}
    ) {
        Task {
            await saving()
            try? await supervisor.withLock({ $0 })?.report(report, for: id)
            workers.withLock { $0.running[worker] = nil }
        }
    }

    func terminate(_ worker: Int32) async {}

    @discardableResult func forceTerminate(_ worker: Int32) async -> Bool {
        workers.withLock { $0.running.removeValue(forKey: worker) != nil }
    }

    func kill(_ worker: Int32) async { await forceTerminate(worker) }

    func isRunning(_ worker: Int32) -> Bool { workers.withLock { $0.running[worker] != nil } }

    func exited(_ worker: Int32) async {
        while isRunning(worker), !Task.isCancelled { try? await Task.sleep(for: .milliseconds(5)) }
    }
}

// The generated client against the helper's handlers, without a socket.
struct InProcessTransport: ClientTransport {
    let api: RemoteAPI
    let device: PairedDevice

    func send(
        _ request: HTTPTypes.HTTPRequest, body: HTTPBody?, baseURL: URL, operationID: String
    ) async throws -> (HTTPTypes.HTTPResponse, HTTPBody?) {
        var head = request
        (head.scheme, head.authority) = ("https", "studio")
        let sent = if let body { try await Data(collecting: body, upTo: 1 << 20) } else { Data() }
        let caller = RemoteCaller(
            key: .random(), device: .init(id: device.id, fingerprint: device.fingerprint, kind: device.kind),
            address: "192.168.1.30")
        let response = try await api.respond(
            to: Request(head: head, body: RequestBody(buffer: ByteBuffer(bytes: sent))), from: { caller },
            on: NIOAsyncTestingChannel())
        let (bytes, continuation) = AsyncThrowingStream.makeStream(of: ArraySlice<UInt8>.self)
        let writing = Task {
            do {
                try await response.body.write(Writer(continuation: continuation))
                continuation.finish()
            } catch {
                continuation.finish(throwing: error)
            }
        }
        continuation.onTermination = { _ in writing.cancel() }
        return (
            HTTPTypes.HTTPResponse(status: response.status, headerFields: response.headers),
            HTTPBody(bytes, length: .unknown)
        )
    }

    private struct Writer: ResponseBodyWriter {
        let continuation: AsyncThrowingStream<ArraySlice<UInt8>, any Error>.Continuation

        func write(_ buffer: ByteBuffer) async throws {
            try Task.checkCancellation()
            continuation.yield(ArraySlice(buffer.readableBytesView))
        }

        func finish(_ trailingHeaders: HTTPFields?) async throws {}
    }
}
