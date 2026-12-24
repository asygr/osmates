import Foundation
import OSMatesRemoteAPI
import OSMatesRemoteProtocol
import OpenAPIRuntime
import Testing

// What a Mac does with the operations about machines, whether it is the fake one or osmatesd's own use cases.
public enum MachineContract: String, CaseIterable, Sendable {
    case pages, aMachineThatIsGone, whyNot, oneEffectForOneKey, turningOnAndOff, forcingOff, restarting, suspending
    case resuming, oneOrderAtATime, forcingOffDuringARestart
    case snapshots, reverting, settings, network, growing, cloning, deleting, creations, jobs, usage, recordings, events

    // A Mac with two machines: “Alpha” runs, and “Beta” is off. Neither has a snapshot.
    public struct Mac: Sendable {
        public var client: Client
        public var alpha: String
        public var beta: String
        // From here on, a guest that is asked to turn off stays on for a while.
        public var delayShutDown: @Sendable () -> Void
        // An agent's session on Alpha is recorded: a look at the screen that gives this picture, then a command.
        public var record: @Sendable (Data) async throws -> Void

        // `client` signs what has to be confirmed.
        public init(
            client: Client, alpha: String, beta: String, delayShutDown: @escaping @Sendable () -> Void,
            record: @escaping @Sendable (Data) async throws -> Void
        ) {
            self.client = client
            self.alpha = alpha
            self.beta = beta
            self.delayShutDown = delayShutDown
            self.record = record
        }
    }

    public func check(_ mac: Mac) async throws {
        switch self {
        case .pages: try await mac.pages()
        case .aMachineThatIsGone: try await mac.aMachineThatIsGone()
        case .whyNot: try await mac.whyNot()
        case .oneEffectForOneKey: try await mac.oneEffectForOneKey()
        case .turningOnAndOff: try await mac.turningOnAndOff()
        case .forcingOff: try await mac.forcingOff()
        case .restarting: try await mac.restarting()
        case .suspending: try await mac.suspending()
        case .resuming: try await mac.resuming()
        case .oneOrderAtATime: try await mac.oneOrderAtATime()
        case .forcingOffDuringARestart: try await mac.forcingOffDuringARestart()
        case .snapshots: try await mac.snapshots()
        case .reverting: try await mac.reverting()
        case .settings: try await mac.settings()
        case .network: try await mac.network()
        case .growing: try await mac.growing()
        case .cloning: try await mac.cloning()
        case .deleting: try await mac.deleting()
        case .creations: try await mac.creations()
        case .jobs: try await mac.jobs()
        case .usage: try await mac.usage()
        case .recordings: try await mac.recordings()
        case .events: try await mac.events()
        }
    }
}

extension MachineContract.Mac {
    typealias Schemas = Components.Schemas

    private func key() -> String { "\"\(UUID().uuidString)\"" }

    private func machine(_ id: String) async throws -> Schemas.Machine {
        try await client.getMachine(path: .init(machineId: id)).ok.body.json
    }

    private func state(_ id: String) async throws -> Schemas.MachineState.Value1Payload? {
        try await machine(id).summary.state.known
    }

    private func action(
        _ kind: Schemas.ActionKind.Value1Payload, of id: String
    ) async throws -> Schemas.Action {
        try #require(try await machine(id).summary.actions.first { $0.kind.known == kind }, "\(kind)")
    }

    private func refusal(_ call: () async throws -> some Sendable) async throws -> Schemas.Problem {
        do {
            _ = try await RemoteFailure.catching { try await call() }
        } catch {
            return try #require(error.problem, "\(error)")
        }
        throw NotRefused()
    }

    private struct NotRefused: Error {}

    private func ended(_ started: Components.Responses.JobStarted) async throws -> Schemas.Job {
        let first = try started.body.json
        #expect(started.headers.location == "/v1/jobs/\(first.id)")
        var job = first
        while job.state.known == .running {
            job = try await client.getJob(path: .init(jobId: first.id), query: .init(wait: 1)).ok.body.json
        }
        #expect(job.id == first.id && job.kind == first.kind)
        return job
    }

    @discardableResult
    private func succeeded(_ started: Components.Responses.JobStarted) async throws -> Schemas.Job {
        let job = try await ended(started)
        #expect(job.state.known == .succeeded, "\(job.problem?.title ?? job.title)")
        return job
    }

    private func start(_ id: String, key: String? = nil) async throws -> Components.Responses.JobStarted {
        try await client.startMachine(path: .init(machineId: id), headers: .init(idempotencyKey: key ?? self.key()))
            .accepted
    }

    private func shutDown(_ id: String) async throws -> Components.Responses.JobStarted {
        try await client.shutDownMachine(path: .init(machineId: id), headers: .init(idempotencyKey: key())).accepted
    }

    private func restart(_ id: String) async throws -> Components.Responses.JobStarted {
        try await client.restartMachine(path: .init(machineId: id), headers: .init(idempotencyKey: key())).accepted
    }

    private func forceOff(_ id: String) async throws -> Components.Responses.JobStarted {
        try await client.forceStopMachine(path: .init(machineId: id), headers: .init(idempotencyKey: key())).accepted
    }

    private func take(_ name: String, of id: String, memory: Bool = false) async throws -> Schemas.Snapshot {
        try await succeeded(
            client.takeSnapshot(
                path: .init(machineId: id), headers: .init(idempotencyKey: key()),
                body: .json(.init(name: name, includesMemory: memory))
            ).accepted)
        return try #require(try await snapshotPage(id).items.first { $0.name == name })
    }

    private func snapshotPage(_ id: String) async throws -> Schemas.SnapshotPage {
        try await client.listSnapshots(path: .init(machineId: id)).ok.body.json
    }

    // MARK: - Reading

    fileprivate func pages() async throws {
        let first = try await client.listMachines(query: .init(limit: 1)).ok.body.json
        #expect(first.items.map(\.name) == ["Alpha"])
        let second = try await client.listMachines(query: .init(limit: 1, cursor: first.nextCursor)).ok.body.json
        #expect(second.items.map(\.name) == ["Beta"] && second.nextCursor == nil)
        #expect(second.items.map(\.id) == [beta])
        for query in [
            Operations.ListMachines.Input.Query(limit: 0), .init(limit: 201), .init(cursor: "a cursor nobody gave"),
        ] {
            let problem = try await refusal { try await client.listMachines(query: query).ok }
            #expect(problem.code.known == .invalidRequest, "\(query)")
        }
    }

    fileprivate func aMachineThatIsGone() async throws {
        let gone = "00000000-0000-4000-8000-000000000000"
        #expect(
            try await refusal { try await client.getMachine(path: .init(machineId: gone)).ok }.code.known
                == .noSuchMachine)
        #expect(
            try await refusal { try await client.getSettings(path: .init(machineId: gone)).ok }.code.known
                == .noSuchMachine)
        #expect(
            try await refusal { try await client.listSnapshots(path: .init(machineId: gone)).ok }.code.known
                == .noSuchMachine)
        #expect(
            try await refusal { try await client.listActivity(path: .init(machineId: gone)).ok }.code.known
                == .noSuchMachine)
        #expect(try await refusal { try await start(gone) }.code.known == .noSuchMachine)
        #expect(
            try await refusal {
                try await client.getSnapshotPicture(path: .init(machineId: alpha, snapshotId: gone)).ok
            }.code.known == .noSuchSnapshot)
        #expect(
            try await refusal { try await client.getSessionUndo(path: .init(machineId: alpha)).ok }.code.known
                == .nothingToUndo)
    }

    // An action that can't run says the same as the request for it.
    fileprivate func whyNot() async throws {
        let running = try await action(.start, of: alpha)
        #expect(!running.isAvailable && running.risk.known == .ordinary)
        #expect(running.problem?.code.known == .machineRunning)
        #expect(try await refusal { try await start(alpha) }.code == running.problem?.code)

        let off = try await action(.shutDown, of: beta)
        #expect(!off.isAvailable && off.problem?.code.known == .machineNotRunning)
        #expect(try await refusal { try await shutDown(beta) }.code == off.problem?.code)

        let delete = try await action(.delete, of: alpha)
        #expect(!delete.isAvailable && delete.risk.known == .confirm)
        #expect(delete.problem?.code.known == .machineRunning)
        #expect(
            try await refusal {
                try await client.deleteMachine(
                    path: .init(machineId: alpha), query: .init(snapshotCount: 0),
                    headers: .init(idempotencyKey: key())
                ).accepted
            }.code == delete.problem?.code)
        #expect(try await action(.start, of: beta).isAvailable)
        #expect(
            try await refusal { try await client.takeControl(path: .init(machineId: alpha)).ok }.code.known == .noAgent)
    }

    // MARK: - Turning on and off

    fileprivate func oneEffectForOneKey() async throws {
        let key = key()
        let first = try await start(beta, key: key)
        let again = try await start(beta, key: key)
        #expect(try first.body.json.id == again.body.json.id)
        try await succeeded(first)
        // Long after it ran, too.
        #expect(try await start(beta, key: key).body.json.id == first.body.json.id)
        let jobs = try await client.listJobs(query: .init(machineId: beta)).ok.body.json.items
        #expect(jobs.count == 1)
        #expect(try await refusal { try await start(alpha, key: key) }.code.known == .idempotencyKeyReused)
    }

    fileprivate func turningOnAndOff() async throws {
        let started = try await succeeded(start(beta))
        #expect(started.kind.known == .start && started.machineId == beta)
        #expect(try await state(beta) == .running)
        try await succeeded(shutDown(beta))
        #expect(try await state(beta) == .off)
    }

    fileprivate func forcingOff() async throws {
        #expect(try await action(.forceStop, of: alpha).risk.known == .confirm)
        try await succeeded(forceOff(alpha))
        #expect(try await state(alpha) == .off)
    }

    fileprivate func restarting() async throws {
        try await succeeded(restart(alpha))
        #expect(try await state(alpha) == .running)
        #expect(try await refusal { try await restart(beta) }.code.known == .machineNotRunning)
    }

    // The restart doesn't turn it on again.
    fileprivate func forcingOffDuringARestart() async throws {
        delayShutDown()
        let restart = try await restart(alpha)
        let id = try restart.body.json.id
        while try await client.getJob(path: .init(jobId: id)).ok.body.json.step == nil { await Task.yield() }
        try await succeeded(forceOff(alpha))
        #expect(try await ended(restart).state.known == .cancelled)
        #expect(try await state(alpha) == .off)
    }

    // A second order waits for nobody: it names the job that has the machine.
    fileprivate func oneOrderAtATime() async throws {
        delayShutDown()
        let first = try await restart(alpha).body.json
        let problem = try await refusal { try await restart(alpha) }
        #expect(problem.code.known == .machineBusy && problem.jobId == first.id)
        let settings = try await client.getSettings(path: .init(machineId: alpha)).ok
        #expect(try settings.body.json.startsAtLogin?.editing.isEditable == false)
        let refused = try await refusal {
            try await client.updateSettings(
                path: .init(machineId: alpha), headers: .init(ifMatch: settings.headers.eTag),
                body: .applicationMergePatchJson(.init(name: "Gamma", startsAtLogin: true))
            ).ok
        }
        #expect(refused.code.known == .machineBusy)
        #expect(try await machine(alpha).summary.name == "Alpha")
        try await succeeded(forceOff(alpha))
    }

    fileprivate func resuming() async throws {
        #expect(
            try await client.resumeMachine(path: .init(machineId: alpha)).ok.body.json.summary.state.known == .running)
        #expect(
            try await refusal { try await client.resumeMachine(path: .init(machineId: beta)).ok }.code.known
                == .notPaused)
    }

    fileprivate func suspending() async throws {
        try await succeeded(
            client.suspendMachine(path: .init(machineId: alpha), headers: .init(idempotencyKey: key())).accepted)
        #expect(try await state(alpha) == .suspended)
        #expect(try await action(.startFromDisk, of: alpha).risk.known == .confirm)
        try await succeeded(
            client.startMachineFromDisk(path: .init(machineId: alpha), headers: .init(idempotencyKey: key())).accepted)
        #expect(try await state(alpha) == .running)
    }

    // MARK: - Snapshots

    fileprivate func snapshots() async throws {
        #expect(try await snapshotPage(beta).items.isEmpty)
        let taken = try await take("Clean", of: beta)
        #expect(taken.contents.known == .disk && taken.origin.known == .person && !taken.isKept)
        #expect(try await machine(beta).snapshotCount == 1)
        let path = Operations.KeepSnapshot.Input.Path(machineId: beta, snapshotId: taken.id)
        #expect(try await client.keepSnapshot(path: path).ok.body.json.isKept)
        #expect(try await client.keepSnapshot(path: path).ok.body.json.isKept)
        let renamed = try await client.updateSnapshot(
            path: .init(machineId: beta, snapshotId: taken.id), body: .applicationMergePatchJson(.init(name: "Fresh"))
        ).ok.body.json
        #expect(renamed.name == "Fresh" && renamed.isKept)
        let released = try await client.releaseSnapshot(path: .init(machineId: beta, snapshotId: taken.id)).ok
        #expect(try !released.body.json.isKept)
        try await succeeded(
            client.deleteSnapshot(
                path: .init(machineId: beta, snapshotId: taken.id), headers: .init(idempotencyKey: key())
            ).accepted)
        #expect(try await snapshotPage(beta).items.isEmpty)
        #expect(
            try await refusal { try await client.keepSnapshot(path: path).ok }.code.known == .noSuchSnapshot)
    }

    fileprivate func reverting() async throws {
        let taken = try await take("Clean", of: beta)
        let page = try await snapshotPage(beta)
        #expect(!page.turnsOff && page.savesFirst.known == .disk)
        #expect(try await snapshotPage(alpha).turnsOff)
        func revert(_ saves: Schemas.SavedFirst) async throws -> Components.Responses.JobStarted {
            try await client.revertSnapshot(
                path: .init(machineId: beta, snapshotId: taken.id), headers: .init(idempotencyKey: key()),
                body: .json(.init(savesFirst: saves))
            ).accepted
        }
        #expect(try await refusal { try await revert(.init(.nothing)) }.code.known == .changedSinceShown)
        let job = try await succeeded(revert(page.savesFirst))
        let after = try await snapshotPage(beta).items
        #expect(after.count == 2 && after.contains { $0.id == job.result?.savedSnapshotId })
    }

    // MARK: - Settings

    fileprivate func settings() async throws {
        let read = try await client.getSettings(path: .init(machineId: beta)).ok
        func update(_ tag: String, _ patch: Schemas.SettingsPatch, of id: String) async throws
            -> Operations.UpdateSettings.Output.Ok
        {
            try await client.updateSettings(
                path: .init(machineId: id), headers: .init(ifMatch: tag), body: .applicationMergePatchJson(patch)
            ).ok
        }
        let changed = try await update(read.headers.eTag, .init(name: "Gamma", cpuCount: 3), of: beta)
        #expect(try changed.body.json.name.value == "Gamma" && changed.body.json.cpuCount?.value == 3)
        #expect(changed.headers.eTag != read.headers.eTag)
        #expect(try await machine(beta).summary.name == "Gamma")
        #expect(
            try await refusal { try await update(read.headers.eTag, .init(name: "Delta"), of: beta) }.code.known
                == .changedSinceShown)

        let running = try await client.getSettings(path: .init(machineId: alpha)).ok
        #expect(try running.body.json.cpuCount?.editing.isEditable == false)
        #expect(try running.body.json.cpuCount?.editing.problem?.code.known == .settingNeedsMachineOff)
        #expect(
            try await refusal { try await update(running.headers.eTag, .init(cpuCount: 3), of: alpha) }.code.known
                == .settingNeedsMachineOff)
        #expect(
            try await refusal { try await update(running.headers.eTag, .init(name: "Gamma"), of: alpha) }.code.known
                == .machineExists)
    }

    fileprivate func network() async throws {
        let read = try await client.getSettings(path: .init(machineId: beta)).ok
        let access = try #require(try read.body.json.internetAccess)
        let other = try #require(access.choices.first { $0.value != access.value }).value
        func change(_ tag: String) async throws -> Operations.ChangeNetwork.Output.Ok {
            try await client.changeNetwork(
                path: .init(machineId: beta), headers: .init(ifMatch: tag, idempotencyKey: key()),
                body: .json(.init(internetAccess: other))
            ).ok
        }
        let changed = try await change(read.headers.eTag)
        #expect(try changed.body.json.internetAccess?.value == other)
        #expect(try await refusal { try await change(read.headers.eTag) }.code.known == .changedSinceShown)
    }

    fileprivate func growing() async throws {
        let disk = try #require(
            try await client.getSettings(path: .init(machineId: beta)).ok.body.json.diskBytes?.value)
        func grow(_ id: String, to size: Int64) async throws -> Components.Responses.JobStarted {
            try await client.growDisk(
                path: .init(machineId: id), headers: .init(idempotencyKey: key()), body: .json(.init(diskBytes: size))
            ).accepted
        }
        #expect(try await refusal { try await grow(beta, to: disk) }.code.known == .invalidRequest)
        #expect(try await refusal { try await grow(alpha, to: disk * 2) }.code.known == .settingNeedsMachineOff)
        try await succeeded(grow(beta, to: disk * 2))
        #expect(try await client.getSettings(path: .init(machineId: beta)).ok.body.json.diskBytes?.value == disk * 2)
    }

    // MARK: - Making and deleting

    fileprivate func cloning() async throws {
        func clone(_ name: String) async throws -> Components.Responses.JobStarted {
            try await client.cloneMachine(
                path: .init(machineId: beta), headers: .init(idempotencyKey: key()), body: .json(.init(name: name))
            ).accepted
        }
        #expect(try await refusal { try await clone("alpha") }.code.known == .machineExists)
        let problem = try await refusal { try await clone(" ") }
        #expect(problem.code.known == .invalidRequest && problem.errors?.map(\.pointer) == ["/name"])
        let job = try await succeeded(clone("Copy"))
        let made = try #require(job.result?.machineId)
        #expect(try await machine(made).summary.name == "Copy")
        #expect(try await client.listMachines().ok.body.json.items.map(\.name) == ["Alpha", "Beta", "Copy"])
    }

    fileprivate func deleting() async throws {
        func delete(_ count: Int) async throws -> Components.Responses.JobStarted {
            try await client.deleteMachine(
                path: .init(machineId: beta), query: .init(snapshotCount: count), headers: .init(idempotencyKey: key())
            ).accepted
        }
        #expect(try await refusal { try await delete(2) }.code.known == .changedSinceShown)
        try await succeeded(delete(0))
        #expect(try await client.listMachines().ok.body.json.items.map(\.name) == ["Alpha"])
        #expect(
            try await refusal { try await client.getMachine(path: .init(machineId: beta)).ok }.code.known
                == .noSuchMachine)
    }

    fileprivate func creations() async throws {
        #expect(try await client.listCreations().ok.body.json.items.isEmpty)
        let gone = "00000000-0000-4000-8000-000000000000"
        #expect(
            try await refusal { try await client.getCreation(path: .init(creationId: gone)).ok }.code.known
                == .noSuchCreation)
        #expect(
            try await refusal {
                try await client.deleteCreation(
                    path: .init(creationId: gone), headers: .init(idempotencyKey: key())
                ).noContent
            }.code.known == .noSuchCreation)
        func create(_ name: String, on system: String) async throws -> Operations.CreateMachine.Output.Accepted {
            try await client.createMachine(
                headers: .init(idempotencyKey: key()),
                body: .json(.init(systemId: system, name: name, password: "a long password", startsWhenReady: false))
            ).accepted
        }
        #expect(try await refusal { try await create("New", on: "no such system") }.code.known == .noSuchSystem)
        let system = try #require(
            try await client.listSystems().ok.body.json.items.first { $0.isAvailable && $0.kind.known != .template })
        #expect(try await refusal { try await create("Alpha", on: system.id) }.code.known == .machineExists)
        let creation = try await create("New", on: system.id).body.json
        #expect(creation.name == "New")
        while try await client.getCreation(path: .init(creationId: creation.id)).ok.body.json.state.known == .running {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(
            try await client.getCreation(path: .init(creationId: creation.id)).ok.body.json.state.known == .done)
        #expect(try await client.listCreations().ok.body.json.items.isEmpty)
        #expect(try await client.listMachines().ok.body.json.items.map(\.name) == ["Alpha", "Beta", "New"])
    }

    fileprivate func jobs() async throws {
        #expect(
            try await refusal { try await client.getJob(path: .init(jobId: "no-such-job")).ok }.code.known
                == .noSuchJob)
        #expect(
            try await refusal { try await client.cancelJob(path: .init(jobId: "no-such-job")).ok }.code.known
                == .noSuchJob)
        let job = try await succeeded(start(beta))
        #expect(try await client.listJobs().ok.body.json.items.map(\.id) == [job.id])
        #expect(try await client.listJobs(query: .init(machineId: alpha)).ok.body.json.items.isEmpty)
        #expect(
            try await refusal {
                try await client.getJob(path: .init(jobId: job.id), query: .init(wait: 31)).ok
            }.code.known == .invalidRequest)
        // One that has ended stays as it is.
        #expect(try await client.cancelJob(path: .init(jobId: job.id)).ok.body.json.state.known == .succeeded)
    }

    fileprivate func usage() async throws {
        let usage = try await client.getMachineUsage(path: .init(machineId: beta)).ok.body.json
        let disk = try await client.getSettings(path: .init(machineId: beta)).ok.body.json.diskBytes?.value
        #expect(usage.diskBytes == disk)
    }

    // MARK: - Recordings

    fileprivate func recordings() async throws {
        let none = try await client.listRecordings(path: .init(machineId: alpha)).ok.body.json
        #expect(none.items.isEmpty && none.nextCursor == nil && !none.isRecording)
        let picture = Data(0..<200)
        try await record(picture)
        let recording = try #require(
            try await client.listRecordings(path: .init(machineId: alpha)).ok.body.json.items.first)
        #expect(recording.agent == "Claude Code" && recording.stepCount == 2 && recording.endedAt != nil)
        #expect(recording.endReason?.known == .sessionEnded)
        #expect(recording.videos.isEmpty && recording.sizeBytes >= picture.count)
        #expect(try await client.listRecordings(path: .init(machineId: beta)).ok.body.json.items.isEmpty)

        func steps(_ query: Operations.ListRecordingSteps.Input.Query) async throws -> Schemas.RecordingStepPage {
            try await client.listRecordingSteps(
                path: .init(machineId: alpha, recordingId: recording.id), query: query
            ).ok.body.json
        }
        let first = try await steps(.init(limit: 1))
        let second = try await steps(.init(limit: 1, cursor: first.nextCursor))
        #expect((first.items + second.items).map(\.step.action.known) == [.look, .run] && second.nextCursor == nil)
        #expect((first.items + second.items).allSatisfy { $0.step.actor.kind.known == .agent })
        let media = try #require(first.items.first?.pictureId)

        func get(_ id: String, range: String? = nil, ifRange: String? = nil) async throws
            -> Operations.GetRecordingMedia.Output
        {
            try await client.getRecordingMedia(
                path: .init(machineId: alpha, recordingId: recording.id, mediaId: id),
                headers: .init(range: range, ifRange: ifRange))
        }
        let whole = try await get(media).ok
        #expect(try await Data(collecting: whole.body.binary, upTo: 1024) == picture)
        let tag = whole.headers.eTag
        for (range, bytes) in [("bytes=10-19", 10..<20), ("bytes=190-", 190..<200), ("bytes=-5", 195..<200)] {
            let part = try await get(media, range: range, ifRange: tag).partialContent
            #expect(part.headers.contentRange == "bytes \(bytes.lowerBound)-\(bytes.upperBound - 1)/200", "\(range)")
            #expect(try await Data(collecting: part.body.binary, upTo: 1024) == picture[bytes], "\(range)")
        }
        // Another version of the file is sent whole.
        let other = try await get(media, range: "bytes=10-19", ifRange: "\"other\"").ok
        #expect(try await Data(collecting: other.body.binary, upTo: 1024) == picture)
        #expect(try await refusal { try await get(media, range: "bytes=200-").ok }.code.known == .invalidRequest)
        #expect(try await refusal { try await get("no-such-file").ok }.code.known == .noSuchMedia)
        #expect(
            try await refusal {
                try await client.listRecordingSteps(path: .init(machineId: beta, recordingId: recording.id)).ok
            }.code.known == .noSuchRecording)
    }

    // MARK: - Events

    fileprivate func events() async throws {
        func read(after id: String?, until last: String) async throws -> [ServerSentEventWithJSONData<Schemas.Event>] {
            let body = try await client.streamEvents(headers: .init(lastEventID: id)).ok.body.textEventStream
            var events: [ServerSentEventWithJSONData<Schemas.Event>] = []
            for try await event in body.asDecodedServerSentEventsWithJSONData(of: Schemas.Event.self) {
                events.append(event)
                if event.event == last { break }
            }
            return events
        }
        let first = try await read(after: nil, until: "caughtUp")
        #expect(first.map(\.event) == ["caughtUp"])
        let seen = try #require(first.last?.id)
        let job = try await succeeded(start(beta))
        let missed = try await read(after: seen, until: "caughtUp")
        #expect(missed.contains { $0.event == "jobChanged" && $0.data?.jobId == job.id })
        #expect(missed.contains { $0.event == "machineChanged" && $0.data?.machineId == beta })
        #expect(!missed.contains { $0.event == "resync" })
        let now = try #require(missed.last?.id)
        #expect(try await read(after: now, until: "caughtUp").map(\.event) == ["caughtUp"])
        // From a run of the Mac's service that ended.
        #expect(try await read(after: "x-7", until: "caughtUp").map(\.event) == ["resync", "caughtUp"])
    }
}
