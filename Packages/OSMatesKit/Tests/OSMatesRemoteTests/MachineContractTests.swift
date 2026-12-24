import Foundation
import OSMatesDomain
import OSMatesExpectations
import OSMatesRemoteAPI
import OSMatesRemoteContract
import OSMatesRemoteProtocol
import OSMatesTesting
import OpenAPIRuntime
import Testing

@testable import OSMatesApplication
@testable import OSMatesRemote

private typealias RemoteFailure = OSMatesRemoteProtocol.RemoteFailure

// This Mac against what the app was written for, and the parts of it that a fake Mac has no part in.
@Suite(.timeLimit(.minutes(2))) struct MachineContractTests {
    static func key() -> String { "\"\(UUID().uuidString)\"" }

    static func ended(_ id: String, on client: Client) async throws -> Schemas.Job {
        while true {
            let job = try await client.getJob(path: .init(jobId: id), query: .init(wait: 1)).ok.body.json
            if job.state.known != .running { return job }
        }
    }

    @Test(arguments: MachineContract.allCases) func thisMacKeepsIt(_ contract: MachineContract) async throws {
        let recorded = RecordedSession()
        let mac = try await ContractMac(recorded: contract == .recordings ? recorded : nil)
        let (alpha, beta) = (try await mac.make("Alpha"), try await mac.make("Beta"))
        try await mac.start(alpha)
        try await contract.check(
            .init(
                client: mac.client, alpha: alpha.description, beta: beta.description,
                delayShutDown: { mac.launcher.ignoresShutDown.withLock { $0 = true } },
                record: { try await recorded.record($0, on: alpha, named: "Alpha") }))
    }

    // A guest that asks its person about unsaved work stays on, and the job says so.
    @Test func shuttingDownNeverCutsThePower() async throws {
        let mac = try await ContractMac(shutDownTimeout: .seconds(1))
        let id = try await mac.make("Alpha")
        try await mac.start(id)
        mac.launcher.ignoresShutDown.withLock { $0 = true }
        let job = try await mac.client.shutDownMachine(
            path: .init(machineId: id.description), headers: .init(idempotencyKey: Self.key())
        ).accepted.body.json
        #expect(try await Self.ended(job.id, on: mac.client).state.known == .failed)
        let control = try #require(mac.launcher.controls.withLock { $0[id] })
        #expect(control.powerOffCount == 0 && control.stopCount == 0)
        let machine = try await mac.client.getMachine(path: .init(machineId: id.description)).ok.body.json
        #expect(machine.summary.state.known == .running)
    }

    // One restart that finds the guest still on leaves it on too. It fails after the Mac has answered with the job.
    @Test func restartingNeverCutsThePower() async throws {
        let mac = try await ContractMac(shutDownTimeout: .seconds(1))
        let id = try await mac.make("Alpha")
        try await mac.start(id)
        mac.launcher.ignoresShutDown.withLock { $0 = true }
        let job = try await mac.client.restartMachine(
            path: .init(machineId: id.description), headers: .init(idempotencyKey: Self.key())
        ).accepted.body.json
        #expect(try await Self.ended(job.id, on: mac.client).state.known == .failed)
        #expect(mac.launcher.controls.withLock { $0[id] }?.powerOffCount == 0)
    }

    @Test func ofTwoOrdersAtOnceOneRuns() async throws {
        let mac = try await ContractMac()
        let id = try await mac.make("Alpha")
        try await mac.start(id)
        mac.launcher.ignoresShutDown.withLock { $0 = true }
        let client = mac.client
        let answers = try await withThrowingTaskGroup(of: (job: String?, problem: Schemas.Problem?).self) { group in
            for _ in 1...4 {
                group.addTask {
                    do {
                        let started = try await RemoteFailure.catching {
                            try await client.restartMachine(
                                path: .init(machineId: id.description), headers: .init(idempotencyKey: Self.key())
                            ).accepted.body.json
                        }
                        return (started.id, nil)
                    } catch let failure as RemoteFailure {
                        return (nil, failure.problem)
                    }
                }
            }
            return try await group.reduce(into: []) { $0.append($1) }
        }
        let started = answers.compactMap(\.job)
        #expect(started.count == 1)
        let problems = answers.compactMap(\.problem)
        #expect(problems.count == 3)
        #expect(problems.allSatisfy { $0.code.known == .machineBusy && $0.jobId == started.first })
    }

    // Free space on the Mac's volume holds it, which no person lifts.
    @Test func aMachineTheMacHoldsIsntResumed() async throws {
        let mac = try await ContractMac()
        let id = try await mac.make("Alpha")
        try await mac.start(id)
        let hold = PauseReason.volumeLow(path: "/disk.img", resumesAt: 6 << 30)
        try await mac.supervisor.report(.paused, detail: .hold(hold), pauseReason: hold, for: id)
        let failure = await #expect(throws: RemoteFailure.self) {
            try await RemoteFailure.catching {
                try await mac.client.resumeMachine(path: .init(machineId: id.description)).ok
            }
        }
        #expect(failure?.problem?.code.known == .notPausedByPerson)
    }

    @Test func aPersonTakesTheMachineFromAnAgentAndUndoesItsSession() async throws {
        let mac = try await ContractMac()
        let id = try await mac.make("Alpha")
        try await mac.start(id)
        mac.processes.run(500, startedAt: Date(timeIntervalSince1970: 500), parent: 1)
        let session = AgentSessionID.process(try #require(mac.processes.owner(500)))
        _ = try await mac.supervisor.takeControl(
            of: id,
            for: LeaseHolder(
                session: session, clientKey: "claude-code", name: "claude-code",
                displayName: "“claude-code” by Anthropic PBC"))
        let path = id.description
        let held = try await mac.client.getMachine(path: .init(machineId: path)).ok.body.json.summary
        #expect(held.agent?.name == "claude-code" && held.agent?.isPaused == false)
        #expect(held.actions.contains { $0.kind.known == .takeControl })
        for _ in 1...2 {
            #expect(try await mac.client.takeControl(path: .init(machineId: path)).ok.body.json.isPaused)
        }
        #expect(try await !mac.client.returnControl(path: .init(machineId: path)).ok.body.json.isPaused)
        _ = try await mac.client.endAgentSession(path: .init(machineId: path)).noContent
        _ = try await mac.client.endAgentSession(path: .init(machineId: path)).noContent
        let ended = try await mac.client.getMachine(path: .init(machineId: path)).ok.body.json.summary
        #expect(ended.agent == nil)

        let undo = try await mac.client.getSessionUndo(path: .init(machineId: path)).ok.body.json
        #expect(undo.agent == "claude-code" && undo.turnsOff)
        let job = try await mac.client.undoAgentSession(
            path: .init(machineId: path), headers: .init(idempotencyKey: Self.key()),
            body: .json(.init(snapshotId: undo.snapshotId))
        ).accepted.body.json
        #expect(try await Self.ended(job.id, on: mac.client).state.known == .succeeded)
    }

    // The trail's calls about this machine, each with how its result came out, and no reads.
    @Test func activityIsTheTrailOfOneMachine() async throws {
        let agent = AuditActor(kind: .agent, session: "s1", client: "Claude Code")
        func call(
            _ seq: UInt64, _ by: AuditActor, tool: String? = nil, op: String? = nil, of name: String = "Alpha",
            detail: [String: AuditValue] = [:]
        ) -> AuditRecord {
            AuditRecord(
                seq: seq, time: "2026-12-24T01:00:0\(seq).000Z", type: .call, by: by,
                machine: AuditMachine(id: nil, name: name), tool: tool.flatMap { AuditToolCall(name: $0, call: "1") },
                op: op, detail: detail, prev: "")
        }
        let failed = AuditRecord(
            seq: 5, time: "2026-12-24T01:00:05.000Z", type: .result, outcome: AuditOutcome(.failed), ref: 4, prev: "")
        let person = AuditActor(kind: .app)
        let mac = try await ContractMac(trail: [
            call(7, person, op: "info"), call(6, person, op: "startMachine", of: "Beta"), failed,
            call(4, agent, tool: "vm_exec"), call(3, agent, tool: "input_actions"), call(2, person, op: "startMachine"),
        ])
        let id = try await mac.make("Alpha").description
        func page(_ query: Operations.ListActivity.Input.Query) async throws -> Schemas.ActivityPage {
            try await mac.client.listActivity(path: .init(machineId: id), query: query).ok.body.json
        }
        let all = try await page(.init())
        #expect(all.items.map(\.action.known) == [.run, .click, .power] && all.nextCursor == nil)
        #expect(all.items.map(\.outcome.known) == [.failed, .done, .done])
        #expect(all.items.first?.actor.name == "Claude Code")
        #expect(try await page(.init(actor: .init(.person))).items.map(\.action.known) == [.power])
        #expect(try await page(.init(sessionId: "s1")).items.count == 2)
        #expect(try await page(.init(limit: 2)).nextCursor == "3")
    }

    // As the app and the command line order it: most as a job, some of them by the machine's ID.
    @Test func activityHasThePersonsJobsAndTurns() async throws {
        let person = AuditActor(kind: .app)
        let id = VirtualMachineID()
        func call(_ seq: UInt64, _ op: String, of name: String = "Alpha", _ detail: [String: AuditValue] = [:])
            -> AuditRecord
        {
            AuditRecord(
                seq: seq, time: "2026-12-24T01:00:0\(seq).000Z", type: .call, by: person,
                machine: AuditMachine(id: nil, name: name), op: op, detail: detail, prev: "")
        }
        let activity = DeviceActivity(
            audit: FakeAuditService(
                entries: try [
                    call(8, JobKind.restart.rawValue, of: "Beta"), call(7, "personControl", ["change": .string("end")]),
                    call(6, "personControl", ["change": .string("resume")]),
                    call(5, "personControl", ["change": .string("pause")]), call(4, JobKind.roam.rawValue),
                    call(3, JobKind.revert.rawValue, of: id.description),
                    call(2, JobKind.restart.rawValue, of: id.description),
                    call(1, JobKind.forceStop.rawValue),
                ].map { record in
                    AuditEntry(
                        file: "a.jsonl", line: Int(record.seq),
                        text: String(decoding: try JSONEncoder().encode(record), as: UTF8.self))
                }))
        let status = VirtualMachineStatus(id: id, name: "Alpha", state: .stopped)
        let page = try await activity.page(of: FoundMachine(ListedMachine(status: status)), limit: 20)
        #expect(
            page.steps.map(\.event) == [
                .endedSession, .returnedControl, .tookControl, .movedThroughStore, .reverted, .restarted, .forcedToStop,
            ])
        #expect(page.steps.allSatisfy { $0.actor == .person })
    }

    @Test func aRemovedDeviceReadsNothingMore() async throws {
        let mac = try await ContractMac()
        let id = try await mac.make("Alpha")
        _ = try await mac.devices.access.removePairedDevice(mac.phone.id)
        await #expect(throws: (any Error).self) {
            try await mac.calls.answer(.machines(.machines, by: mac.phone.id)).machines()
        }
        await #expect(throws: DeviceRefusalReason.self) {
            try await mac.calls.answer(.order(.start(id.description), run: UUID())).machines()
        }
        #expect(mac.launcher.controls.withLock { $0.isEmpty })
    }

    // An order runs under a request that was admitted for the same operation on the same machine, once.
    @Test func anOrderNeedsItsOwnRequest() async throws {
        let mac = try await ContractMac()
        let (alpha, beta) = (try await mac.make("Alpha").description, try await mac.make("Beta").description)
        let run = try await mac.devices.access.run("startMachine", of: alpha, by: mac.phone.id)
        for order in [MachineOrder.start(beta), .delete(alpha, snapshotCount: 0)] {
            await #expect(throws: DeviceRefusalReason.notAdmitted) {
                try await mac.calls.answer(.order(order, run: run)).machines()
            }
        }
        _ = try await mac.calls.answer(.order(.start(alpha), run: run)).machines()
        await #expect(throws: DeviceRefusalReason.notAdmitted) {
            try await mac.calls.answer(.order(.start(alpha), run: run)).machines()
        }
    }

    // A Linux machine has no kept password, which its refusal says. The body may be left out.
    @Test func signingInNeedsAMachineThatRunsAndAKeptPassword() async throws {
        let mac = try await ContractMac()
        let id = try await mac.make("Alpha")
        func signIn(locked: Bool? = nil) async throws -> Components.Schemas.Job {
            try await RemoteFailure.catching {
                try await mac.client.signIn(
                    path: .init(machineId: id.description),
                    headers: .init(idempotencyKey: Self.key()),
                    body: locked.map { .json(.init(isLocked: $0)) }
                ).accepted.body.json
            }
        }
        let off = await #expect(throws: RemoteFailure.self) { try await signIn() }
        #expect(off?.problem?.code.known == .machineNotRunning)
        try await mac.start(id)
        for locked in [nil, true] {
            let refused = await #expect(throws: RemoteFailure.self) { try await signIn(locked: locked) }
            #expect(refused?.problem?.code.known == .guestUnavailable)
            #expect(refused?.problem?.title.contains("no password for a Linux machine") == true)
        }
    }

    @Test func theCapabilitiesAreWhatThisMacHas() async throws {
        let mac = try await ContractMac()
        let capabilities = try await mac.client.getMac().ok.body.json.capabilities.compactMap(\.known)
        #expect(Set(capabilities).isSuperset(of: [.createMachines, .cloneMachines, .snapshots, .settings]))
        #expect(!capabilities.contains(.moves) && !capabilities.contains(.receiveMachines))
        #expect(!capabilities.contains(.recordings))
        let recording = try await ContractMac(recorded: RecordedSession())
        #expect(try await recording.client.getMac().ok.body.json.capabilities.contains { $0.known == .recordings })
    }

    // A person lets one Mac send machines, by the name it has in their store, and takes that back. A phone never does.
    @Test func onlyAMacMaySendMachines() async throws {
        let studio = DeviceWorld.device(name: "Studio", kind: .mac)
        let phone = DeviceWorld.device()
        let world = DeviceWorld([studio, phone])
        try await world.access.serve()
        try await world.access.allowArrivals(from: studio.id, as: "ab")
        #expect(try world.store.load().device(studio.id)?.sendsAs == "ab")
        try await world.access.allowArrivals(from: studio.id, as: nil)
        #expect(try world.store.load().device(studio.id)?.sendsAs == nil)
        await #expect(throws: DeviceRefusalReason.notPaired) {
            try await world.access.allowArrivals(from: phone.id, as: "ab")
        }
    }

    // Every order goes by the document's name for it, or the request it came in is never found.
    @Test func everyOrderIsAnOperation() {
        let orders: [MachineOrder] = [
            .start("m"), .startFromDisk("m"), .suspend("m"), .shutDown("m"), .restart("m"), .forceStop("m"),
            .resume("m"), .create(.init(system: "debian-13", name: "New")), .deleteCreation("c"), .resumeCreation("c"),
            .clone("m", name: "Copy", snapshot: nil, replacesTPM: false, acceptsStall: false),
            .delete("m", snapshotCount: 0), .cancelJob("j"), .takeControl("m"), .returnControl("m"), .endSession("m"),
            .undoSession("m", snapshot: "s"), .takeSnapshot("m", name: nil, includesMemory: true, acceptsStall: false),
            .renameSnapshot("m", "s", name: "New"), .keepSnapshot("m", "s"), .releaseSnapshot("m", "s"),
            .deleteSnapshot("m", "s", acceptsStall: false), .revert("m", "s", savesFirst: .disk),
            .changeSettings("m", ServedSettingsPatch(), ifMatch: "t"),
            .changeNetwork("m", network: nil, internetAccess: nil, ifMatch: "t"), .growDisk("m", size: 1),
            .move("m", to: "mac", volume: nil), .takeBack("m"), .receive(machine: "m", store: "s", volume: nil),
            .signIn("m", locked: false),
        ]
        for order in orders { #expect(OperationRule.all[order.operation] != nil, "\(order.operation)") }
        #expect(Set(orders.map(\.operation)).count == orders.count)
    }
}

extension DeviceReply {
    @discardableResult func machines() throws -> MachineAnswer {
        switch self {
        case .machines(let answer): return answer
        case .refused(let reason): throw reason
        case .problem(let problem): throw problem
        default: throw ServiceError.invalidInput("another reply")
        }
    }
}
