import Foundation
import OSMatesApplication
import OSMatesDomain
import OSMatesRemoteAPI
import OSMatesRemoteProtocol
import OpenAPIRuntime

// Machines, their jobs, snapshots and settings. osmatesd reads and does it all; this puts it in the document's types.
extension RemoteOperations {
    private typealias JobStarted = Components.Responses.JobStarted

    private var kind: OperationRule.Caller { RemoteCaller.current?.kind ?? .anyone }

    private func read(_ read: MachineRead) async throws -> MachineAnswer {
        try await machines(.machines(read, by: caller()))
    }

    private func order(_ order: MachineOrder) async throws -> MachineAnswer {
        guard let run = RemoteCaller.run else { throw ProblemError(.notAdmitted) }
        return try await machines(.order(order, run: run))
    }

    private func machines(_ call: DeviceCall) async throws -> MachineAnswer {
        switch try await answer(call) {
        case .machines(let answer): return answer
        case .problem(let problem): throw ProblemError(problem)
        default: throw Self.otherReply
        }
    }

    private func started(_ order: MachineOrder) async throws -> JobStarted {
        guard case .job(let job) = try await self.order(order) else { throw Self.otherReply }
        return .init(headers: .init(location: "/v1/jobs/\(job.id)"), body: .json(.init(job)))
    }

    // MARK: - Reading

    func listMachines(_ input: Operations.ListMachines.Input) async throws -> Operations.ListMachines.Output {
        guard case .machines(let machines) = try await read(.machines) else { throw Self.otherReply }
        let page = try Page(machines, limit: input.query.limit, cursor: input.query.cursor) { $0.id.description }
        let kind = kind
        return .ok(.init(body: .json(.init(items: page.items.map { .init($0, for: kind) }, nextCursor: page.next))))
    }

    func getMachine(_ input: Operations.GetMachine.Input) async throws -> Operations.GetMachine.Output {
        .ok(.init(body: .json(try machine(try await read(.machine(input.path.machineId))))))
    }

    private func machine(_ answer: MachineAnswer) throws -> Schemas.Machine {
        guard case .machine(let machine) = answer else { throw Self.otherReply }
        return .init(machine, for: kind)
    }

    func getMachinePicture(
        _ input: Operations.GetMachinePicture.Input
    ) async throws -> Operations.GetMachinePicture.Output {
        guard case .picture(let picture) = try await read(.picture(machine: input.path.machineId)) else {
            throw Self.otherReply
        }
        guard let picture else { throw ProblemError(404, .noPicture, "There is no picture of this machine.") }
        let tag = PictureTag(picture.png)
        if tag.matches(input.headers.ifNoneMatch) { return .notModified(.init()) }
        return .ok(.init(headers: .init(eTag: tag.text), body: .png(HTTPBody(picture.png))))
    }

    func getMachineUsage(_ input: Operations.GetMachineUsage.Input) async throws -> Operations.GetMachineUsage.Output {
        guard case .usage(let usage) = try await read(.usage(machine: input.path.machineId)) else {
            throw Self.otherReply
        }
        return .ok(.init(body: .json(.init(usage))))
    }

    func listActivity(_ input: Operations.ListActivity.Input) async throws -> Operations.ListActivity.Output {
        let query = input.query
        let actor = query.actor.map { ServedStep.Actor(rawValue: $0.text) }
        if case .some(nil) = actor { throw ProblemError(400, .invalidRequest, "actor is agent, person or osmates.") }
        let before = query.cursor.map { UInt64($0) }
        if case .some(nil) = before { throw Page<ServedStep>.expired }
        let limit = try Page<ServedStep>.length(query.limit)
        guard
            case .activity(let steps, let next) = try await read(
                .activity(
                    machine: input.path.machineId, session: query.sessionId, actor: actor ?? nil,
                    before: before ?? nil, limit: limit))
        else { throw Self.otherReply }
        return .ok(.init(body: .json(.init(items: steps.map { .init($0) }, nextCursor: next.map { String($0) }))))
    }

    // MARK: - Jobs

    func listJobs(_ input: Operations.ListJobs.Input) async throws -> Operations.ListJobs.Output {
        guard case .jobs(let jobs) = try await read(.jobs(machine: input.query.machineId)) else {
            throw Self.otherReply
        }
        let page = try Page(jobs, limit: input.query.limit, cursor: input.query.cursor) { $0.id.description }
        return .ok(.init(body: .json(.init(items: page.items.map { .init($0) }, nextCursor: page.next))))
    }

    func getJob(_ input: Operations.GetJob.Input) async throws -> Operations.GetJob.Output {
        let wait = input.query.wait ?? 0
        guard (0...30).contains(wait) else { throw ProblemError(400, .invalidRequest, "wait is 0 to 30 seconds.") }
        guard case .job(let job) = try await read(.job(input.path.jobId, wait: .seconds(wait))) else {
            throw Self.otherReply
        }
        return .ok(.init(body: .json(.init(job))))
    }

    func cancelJob(_ input: Operations.CancelJob.Input) async throws -> Operations.CancelJob.Output {
        guard case .job(let job) = try await order(.cancelJob(input.path.jobId)) else { throw Self.otherReply }
        return .ok(.init(body: .json(.init(job))))
    }

    // MARK: - Power

    func startMachine(_ input: Operations.StartMachine.Input) async throws -> Operations.StartMachine.Output {
        .accepted(try await started(.start(input.path.machineId)))
    }

    func startMachineFromDisk(
        _ input: Operations.StartMachineFromDisk.Input
    ) async throws -> Operations.StartMachineFromDisk.Output {
        .accepted(try await started(.startFromDisk(input.path.machineId)))
    }

    func suspendMachine(_ input: Operations.SuspendMachine.Input) async throws -> Operations.SuspendMachine.Output {
        .accepted(try await started(.suspend(input.path.machineId)))
    }

    func shutDownMachine(_ input: Operations.ShutDownMachine.Input) async throws -> Operations.ShutDownMachine.Output {
        .accepted(try await started(.shutDown(input.path.machineId)))
    }

    func restartMachine(_ input: Operations.RestartMachine.Input) async throws -> Operations.RestartMachine.Output {
        .accepted(try await started(.restart(input.path.machineId)))
    }

    func forceStopMachine(
        _ input: Operations.ForceStopMachine.Input
    ) async throws -> Operations.ForceStopMachine.Output {
        .accepted(try await started(.forceStop(input.path.machineId)))
    }

    func resumeMachine(_ input: Operations.ResumeMachine.Input) async throws -> Operations.ResumeMachine.Output {
        .ok(.init(body: .json(try machine(try await order(.resume(input.path.machineId))))))
    }

    // MARK: - Creating, cloning, deleting

    func listSystems(_ input: Operations.ListSystems.Input) async throws -> Operations.ListSystems.Output {
        guard case .systems(let systems) = try await read(.systems) else { throw Self.otherReply }
        let page = try Page(systems, limit: input.query.limit, cursor: input.query.cursor) { $0.id }
        return .ok(.init(body: .json(.init(items: page.items.map { .init($0) }, nextCursor: page.next))))
    }

    func estimateMachine(_ input: Operations.EstimateMachine.Input) async throws -> Operations.EstimateMachine.Output {
        var check = FieldCheck()
        let size = check.size(input.query.diskBytes, "/diskBytes")
        try check.finish()
        let read = MachineRead.estimate(system: input.path.systemId, diskSize: size, volume: input.query.volumeId)
        guard case .estimate(let estimate) = try await self.read(read) else { throw Self.otherReply }
        return .ok(.init(body: .json(.init(estimate))))
    }

    func listCreations(_ input: Operations.ListCreations.Input) async throws -> Operations.ListCreations.Output {
        guard case .creations(let creations) = try await read(.creations) else { throw Self.otherReply }
        let page = try Page(creations, limit: input.query.limit, cursor: input.query.cursor) { $0.id.description }
        return .ok(.init(body: .json(.init(items: page.items.map { .init($0) }, nextCursor: page.next))))
    }

    private func creation(_ answer: MachineAnswer) throws -> Schemas.Creation {
        guard case .creation(let creation) = answer else { throw Self.otherReply }
        return .init(creation)
    }

    func getCreation(_ input: Operations.GetCreation.Input) async throws -> Operations.GetCreation.Output {
        .ok(.init(body: .json(try creation(try await read(.creation(input.path.creationId))))))
    }

    func createMachine(_ input: Operations.CreateMachine.Input) async throws -> Operations.CreateMachine.Output {
        guard case .json(let body) = input.body else { throw Self.unreadable }
        let creation = try creation(try await order(.create(.init(body))))
        return .accepted(.init(headers: .init(location: "/v1/creations/\(creation.id)"), body: .json(creation)))
    }

    func resumeCreation(_ input: Operations.ResumeCreation.Input) async throws -> Operations.ResumeCreation.Output {
        .accepted(.init(body: .json(try creation(try await order(.resumeCreation(input.path.creationId))))))
    }

    func deleteCreation(_ input: Operations.DeleteCreation.Input) async throws -> Operations.DeleteCreation.Output {
        _ = try await order(.deleteCreation(input.path.creationId))
        return .noContent
    }

    func cloneMachine(_ input: Operations.CloneMachine.Input) async throws -> Operations.CloneMachine.Output {
        guard case .json(let body) = input.body else { throw Self.unreadable }
        var check = FieldCheck()
        check.name(body.name, "/name")
        try check.finish()
        return .accepted(
            try await started(
                .clone(
                    input.path.machineId, name: body.name, snapshot: body.snapshotId,
                    replacesTPM: body.replacesTPM ?? false, acceptsStall: body.acceptsStall ?? false)))
    }

    func deleteMachine(_ input: Operations.DeleteMachine.Input) async throws -> Operations.DeleteMachine.Output {
        .accepted(try await started(.delete(input.path.machineId, snapshotCount: input.query.snapshotCount)))
    }

    // MARK: - Moving

    func listMoveTargets(_ input: Operations.ListMoveTargets.Input) async throws -> Operations.ListMoveTargets.Output {
        guard case .moveTargets(let targets) = try await read(.moveTargets(machine: input.path.machineId)) else {
            throw Self.otherReply
        }
        let page = try Page(targets, limit: input.query.limit, cursor: input.query.cursor) { $0.mac }
        return .ok(.init(body: .json(.init(items: page.items.map { .init($0) }, nextCursor: page.next))))
    }

    func moveMachine(_ input: Operations.MoveMachine.Input) async throws -> Operations.MoveMachine.Output {
        guard case .json(let body) = input.body else { throw Self.unreadable }
        return .accepted(
            try await started(.move(input.path.machineId, to: body.targetMacId, volume: body.volumeId)))
    }

    func takeMachineBack(_ input: Operations.TakeMachineBack.Input) async throws -> Operations.TakeMachineBack.Output {
        .accepted(try await started(.takeBack(input.path.machineId)))
    }

    func receiveMachine(_ input: Operations.ReceiveMachine.Input) async throws -> Operations.ReceiveMachine.Output {
        guard case .json(let body) = input.body else { throw Self.unreadable }
        return .accepted(
            try await started(.receive(machine: body.machineId, store: body.storeId, volume: body.volumeId)))
    }

    // MARK: - The agent

    private func agent(_ order: MachineOrder) async throws -> Components.Responses.Agent {
        guard case .agent(let agent) = try await self.order(order) else { throw Self.otherReply }
        return .init(body: .json(.init(agent)))
    }

    func takeControl(_ input: Operations.TakeControl.Input) async throws -> Operations.TakeControl.Output {
        .ok(try await agent(.takeControl(input.path.machineId)))
    }

    func returnControl(_ input: Operations.ReturnControl.Input) async throws -> Operations.ReturnControl.Output {
        .ok(try await agent(.returnControl(input.path.machineId)))
    }

    func endAgentSession(_ input: Operations.EndAgentSession.Input) async throws -> Operations.EndAgentSession.Output {
        _ = try await order(.endSession(input.path.machineId))
        return .noContent
    }

    func getSessionUndo(_ input: Operations.GetSessionUndo.Input) async throws -> Operations.GetSessionUndo.Output {
        guard case .undo(let undo) = try await read(.undo(machine: input.path.machineId)) else {
            throw Self.otherReply
        }
        return .ok(.init(body: .json(.init(undo))))
    }

    func undoAgentSession(
        _ input: Operations.UndoAgentSession.Input
    ) async throws -> Operations.UndoAgentSession.Output {
        guard case .json(let body) = input.body else { throw Self.unreadable }
        return .accepted(try await started(.undoSession(input.path.machineId, snapshot: body.snapshotId)))
    }

    func signIn(_ input: Operations.SignIn.Input) async throws -> Operations.SignIn.Output {
        let isLocked = if case .json(let body)? = input.body { body.isLocked ?? false } else { false }
        return .accepted(try await started(.signIn(input.path.machineId, locked: isLocked)))
    }

    // MARK: - Snapshots

    func listSnapshots(_ input: Operations.ListSnapshots.Input) async throws -> Operations.ListSnapshots.Output {
        guard case .snapshots(let snapshots) = try await read(.snapshots(machine: input.path.machineId)) else {
            throw Self.otherReply
        }
        let page = try Page(snapshots.items, limit: input.query.limit, cursor: input.query.cursor) {
            $0.id.uuidString
        }
        return .ok(
            .init(
                body: .json(
                    .init(
                        items: page.items.map { .init($0) }, nextCursor: page.next,
                        savesFirst: .init(text: snapshots.savesFirst.rawValue), turnsOff: snapshots.turnsOff,
                        savesFirstProblem: snapshots.savesFirstProblem.map { .init($0) }))))
    }

    private func snapshot(_ answer: MachineAnswer) throws -> Schemas.Snapshot {
        guard case .snapshot(let snapshot) = answer else { throw Self.otherReply }
        return .init(snapshot)
    }

    func getSnapshot(_ input: Operations.GetSnapshot.Input) async throws -> Operations.GetSnapshot.Output {
        let answer = try await read(.snapshot(machine: input.path.machineId, input.path.snapshotId))
        return .ok(.init(body: .json(try snapshot(answer))))
    }

    func getSnapshotPicture(
        _ input: Operations.GetSnapshotPicture.Input
    ) async throws -> Operations.GetSnapshotPicture.Output {
        let answer = try await read(.snapshotPicture(machine: input.path.machineId, input.path.snapshotId))
        guard case .picture(let picture) = answer else { throw Self.otherReply }
        guard let picture else { throw ProblemError(404, .noPicture, "There is no picture of this snapshot.") }
        let png = input.query.size == .full ? picture.png : SmallPicture.png(of: picture.png) ?? picture.png
        let tag = PictureTag(png)
        if tag.matches(input.headers.ifNoneMatch) { return .notModified(.init()) }
        return .ok(.init(headers: .init(eTag: tag.text), body: .png(HTTPBody(png))))
    }

    func takeSnapshot(_ input: Operations.TakeSnapshot.Input) async throws -> Operations.TakeSnapshot.Output {
        guard case .json(let body) = input.body else { throw Self.unreadable }
        var check = FieldCheck()
        if let name = body.name { check.snapshotName(name, "/name") }
        try check.finish()
        return .accepted(
            try await started(
                .takeSnapshot(
                    input.path.machineId, name: body.name, includesMemory: body.includesMemory,
                    acceptsStall: body.acceptsStall ?? false)))
    }

    func updateSnapshot(_ input: Operations.UpdateSnapshot.Input) async throws -> Operations.UpdateSnapshot.Output {
        guard case .applicationMergePatchJson(let body) = input.body else { throw Self.unreadable }
        var check = FieldCheck()
        if let name = body.name { check.snapshotName(name, "/name") }
        try check.finish()
        let order = MachineOrder.renameSnapshot(input.path.machineId, input.path.snapshotId, name: body.name)
        return .ok(.init(body: .json(try snapshot(try await self.order(order)))))
    }

    func keepSnapshot(_ input: Operations.KeepSnapshot.Input) async throws -> Operations.KeepSnapshot.Output {
        let answer = try await order(.keepSnapshot(input.path.machineId, input.path.snapshotId))
        return .ok(.init(body: .json(try snapshot(answer))))
    }

    func releaseSnapshot(_ input: Operations.ReleaseSnapshot.Input) async throws -> Operations.ReleaseSnapshot.Output {
        let answer = try await order(.releaseSnapshot(input.path.machineId, input.path.snapshotId))
        return .ok(.init(body: .json(try snapshot(answer))))
    }

    func deleteSnapshot(_ input: Operations.DeleteSnapshot.Input) async throws -> Operations.DeleteSnapshot.Output {
        .accepted(
            try await started(
                .deleteSnapshot(
                    input.path.machineId, input.path.snapshotId, acceptsStall: input.query.acceptsStall ?? false)))
    }

    func revertSnapshot(_ input: Operations.RevertSnapshot.Input) async throws -> Operations.RevertSnapshot.Output {
        guard case .json(let body) = input.body else { throw Self.unreadable }
        guard let savesFirst = ServedSavedFirst(rawValue: body.savesFirst.text) else {
            throw ProblemError(
                400, .invalidRequest, "The request has something wrong in it.",
                errors: [.init(pointer: "/savesFirst", detail: "nothing, disk or diskAndMemory.")])
        }
        return .accepted(
            try await started(.revert(input.path.machineId, input.path.snapshotId, savesFirst: savesFirst)))
    }

    // MARK: - Settings

    private func settings(_ answer: MachineAnswer) throws -> (tag: String, value: Schemas.Settings) {
        guard case .settings(let settings) = answer else { throw Self.otherReply }
        return (settings.tag, .init(settings))
    }

    func getSettings(_ input: Operations.GetSettings.Input) async throws -> Operations.GetSettings.Output {
        let settings = try settings(try await read(.settings(machine: input.path.machineId)))
        return .ok(.init(headers: .init(eTag: settings.tag), body: .json(settings.value)))
    }

    func updateSettings(_ input: Operations.UpdateSettings.Input) async throws -> Operations.UpdateSettings.Output {
        guard case .applicationMergePatchJson(let body) = input.body else { throw Self.unreadable }
        let order = MachineOrder.changeSettings(
            input.path.machineId, try ServedSettingsPatch(body), ifMatch: input.headers.ifMatch)
        let settings = try settings(try await self.order(order))
        return .ok(.init(headers: .init(eTag: settings.tag), body: .json(settings.value)))
    }

    func changeNetwork(_ input: Operations.ChangeNetwork.Input) async throws -> Operations.ChangeNetwork.Output {
        guard case .json(let body) = input.body else { throw Self.unreadable }
        guard body.network != nil || body.internetAccess != nil else {
            throw ProblemError(400, .invalidRequest, "The request changes no setting.")
        }
        let order = MachineOrder.changeNetwork(
            input.path.machineId, network: body.network, internetAccess: body.internetAccess,
            ifMatch: input.headers.ifMatch)
        let settings = try settings(try await self.order(order))
        return .ok(.init(headers: .init(eTag: settings.tag), body: .json(settings.value)))
    }

    func growDisk(_ input: Operations.GrowDisk.Input) async throws -> Operations.GrowDisk.Output {
        guard case .json(let body) = input.body else { throw Self.unreadable }
        var check = FieldCheck()
        let size = check.size(body.diskBytes, "/diskBytes")
        try check.finish()
        return .accepted(try await started(.growDisk(input.path.machineId, size: size ?? 0)))
    }

    // MARK: - Events

    func streamEvents(_ input: Operations.StreamEvents.Input) async throws -> Operations.StreamEvents.Output {
        let last = input.headers.lastEventID
        guard (last?.utf8.count ?? 0) <= 128 else { throw Self.unreadable }
        let stream = try await events.stream(after: last, for: caller())
            .asEncodedServerSentEventsWithJSONData()
        return .ok(.init(body: .textEventStream(HTTPBody(stream, length: .unknown, iterationBehavior: .single))))
    }
}
