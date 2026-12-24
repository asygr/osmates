import Foundation
import OSMatesRemoteAPI
import OSMatesRemoteProtocol

// Power, creating, cloning and deleting, and the jobs they start.
extension FakeAPI {
    typealias ActionKind = Components.Schemas.ActionKind.Value1Payload
    typealias JobStarted = Components.Responses.JobStarted

    // Refuses what the machine's actions say isn't available, with the reason the list gave.
    @discardableResult
    func machine(_ id: String, for kind: ActionKind) throws -> Components.Schemas.Machine {
        let machine = try machine(id)
        guard state.withLock({ $0.contents.pace != nil }) else { return machine }
        guard let action = machine.summary.actions.first(where: { $0.kind.known == kind }) else {
            throw ProblemError(404, .noSuchOperation, "“\(machine.summary.name)” can’t do that.")
        }
        guard action.isAvailable else {
            var refusal = ProblemError(
                409, action.problem?.code.known ?? .machineBusy, action.problem?.title ?? "That can’t be done now.")
            (refusal.machineID, refusal.jobID) = (id, action.problem?.jobId)
            throw refusal
        }
        return machine
    }

    static func started(_ job: Components.Schemas.Job) -> JobStarted {
        .init(headers: .init(location: "/v1/jobs/\(job.id)"), body: .json(job))
    }

    static func step(_ kind: StepKind, bytes: Int64? = nil) -> Components.Schemas.Step {
        .init(kind: .init(kind), doneBytes: bytes.map { _ in 0 }, totalBytes: bytes)
    }

    private func power(
        _ id: String, _ action: ActionKind, _ work: Work, to end: Components.Schemas.MachineState.Value1Payload,
        isCounted: Bool = false
    ) throws -> JobStarted {
        try machine(id, for: action)
        if isCounted { state.withLock { $0.startCount += 1 } }
        var work = work
        work.machineID = id
        let job = begin(work) { contents, _ in
            contents.change(id) {
                $0.summary.state = .init(end)
                if end != .running { $0.summary.agent = nil }
            }
        }
        return Self.started(job)
    }

    public func startMachine(_ input: Operations.StartMachine.Input) async throws -> Operations.StartMachine.Output {
        .accepted(
            try power(
                input.path.machineId, .start,
                .init(
                    kind: .start, title: "Starting", steps: [Self.step(.startingSystem)], state: .starting,
                    step: (.power, "Started the machine")), to: .running, isCounted: true))
    }

    public func startMachineFromDisk(_ input: Operations.StartMachineFromDisk.Input) async throws
        -> Operations.StartMachineFromDisk.Output
    {
        .accepted(
            try power(
                input.path.machineId, .startFromDisk,
                .init(
                    kind: .startFromDisk, title: "Starting From the Disk", steps: [Self.step(.startingSystem)],
                    state: .starting, step: (.power, "Started the machine from its disk")), to: .running))
    }

    public func suspendMachine(_ input: Operations.SuspendMachine.Input) async throws
        -> Operations.SuspendMachine.Output
    {
        .accepted(
            try power(
                input.path.machineId, .suspend,
                .init(
                    kind: .suspend, title: "Suspending", steps: [Self.step(.saving)], state: .stopping,
                    stateTitle: "Suspending", step: (.power, "Suspended the machine")), to: .suspended))
    }

    public func shutDownMachine(_ input: Operations.ShutDownMachine.Input) async throws
        -> Operations.ShutDownMachine.Output
    {
        .accepted(
            try power(
                input.path.machineId, .shutDown,
                .init(
                    kind: .shutDown, title: "Shutting Down", steps: [Self.step(.shuttingDown)], state: .stopping,
                    stateTitle: "Shutting down", step: (.power, "Shut down the machine")), to: .off))
    }

    public func restartMachine(_ input: Operations.RestartMachine.Input) async throws
        -> Operations.RestartMachine.Output
    {
        .accepted(
            try power(
                input.path.machineId, .restart,
                .init(
                    kind: .restart, title: "Restarting", steps: [Self.step(.shuttingDown), Self.step(.startingSystem)],
                    state: .stopping, stateTitle: "Restarting", step: (.power, "Restarted the machine")), to: .running))
    }

    // It cuts off the work that shuts the machine down.
    public func forceStopMachine(_ input: Operations.ForceStopMachine.Input) async throws
        -> Operations.ForceStopMachine.Output
    {
        let id = input.path.machineId
        try machine(id, for: .forceStop)
        for job in state.withLock({ $0.contents.jobs.filter { $0.machineId == id && $0.state.known == .running } }) {
            cancel(job.id)
        }
        let job = begin(
            .init(
                kind: .forceStop, title: "Stopping", machineID: id, steps: [Self.step(.stopping)], state: .stopping,
                step: (.power, "Forced the machine to stop"))
        ) { contents, _ in
            contents.change(id) {
                $0.summary.state = .init(.off)
                $0.summary.agent = nil
            }
        }
        return .accepted(Self.started(job))
    }

    public func resumeMachine(_ input: Operations.ResumeMachine.Input) async throws -> Operations.ResumeMachine.Output {
        let id = input.path.machineId
        let now = try machine(id)
        switch now.summary.state.known {
        case .running: return .ok(.init(body: .json(now)))
        case .paused:
            change(id) { $0.summary.state = .init(.running) }
            return .ok(.init(body: .json(try machine(id))))
        default: throw ProblemError(409, .notPaused, "“\(now.summary.name)” isn’t paused.")
        }
    }

    public func deleteMachine(_ input: Operations.DeleteMachine.Input) async throws -> Operations.DeleteMachine.Output {
        let id = input.path.machineId
        guard input.query.snapshotCount == state.withLock({ $0.contents.snapshots[id]?.count ?? 0 }) else {
            throw ProblemError(409, .changedSinceShown, "The machine has other snapshots now.")
        }
        try machine(id, for: .delete)
        let job = begin(
            .init(kind: .delete, title: "Deleting", machineID: id, steps: [Self.step(.finishing)])
        ) { contents, _ in
            contents.machines.removeAll { $0.summary.id == id }
            contents.snapshots[id] = nil
        }
        return .accepted(Self.started(job))
    }

    public func cloneMachine(_ input: Operations.CloneMachine.Input) async throws -> Operations.CloneMachine.Output {
        guard case .json(let request) = input.body else { throw ProblemError(400, .invalidRequest, "No name.") }
        let source = try machine(input.path.machineId, for: .clone)
        try checkName(request.name)
        if source.hardware.tpm == true, request.replacesTPM != true {
            throw ProblemError(409, .newTPMNeeded, "The copy gets a new TPM.")
        }
        if let snapshot = request.snapshotId { _ = try self.snapshot(snapshot, of: source.summary.id) }
        let id = state.withLock { state in
            state.jobCount += 1
            return "clone\(state.jobCount)"
        }
        let job = begin(
            .init(
                kind: .clone, title: "Cloning", machineID: source.summary.id,
                steps: [Self.step(.copying, bytes: 21 << 30), Self.step(.finishing)], canCancel: true)
        ) { contents, result in
            var clone = source
            clone.summary.id = id
            clone.summary.name = request.name
            clone.summary.state = .init(.off)
            clone.summary.stateTitle = nil
            clone.summary.agent = nil
            clone.summary.isTemplate = false
            clone.guest.userName = nil
            contents.machines.append(clone)
            contents.settings[id] = contents.settings[source.summary.id]
            contents.settings[id]?.name.value = request.name
            contents.usage[id] = contents.usage[source.summary.id]
            result.machineId = id
        }
        return .accepted(Self.started(job))
    }

    func checkName(_ name: String) throws {
        guard !name.trimmingCharacters(in: .whitespaces).isEmpty else {
            throw ProblemError(
                400, .invalidRequest, "The machine needs a name.",
                errors: [.init(pointer: "/name", detail: "Enter a name.")])
        }
        let isTaken = state.withLock { state in
            state.contents.machines.contains { $0.summary.name.caseInsensitiveCompare(name) == .orderedSame }
                || state.contents.creations.contains { $0.name.caseInsensitiveCompare(name) == .orderedSame }
        }
        guard !isTaken else { throw ProblemError(409, .machineExists, "There is already a machine called “\(name)”.") }
    }

    // MARK: - Creating

    public func listSystems(_ input: Operations.ListSystems.Input) async throws -> Operations.ListSystems.Output {
        let (page, next) = try Self.page(state.withLock { $0.contents.catalog }, input.query.limit, input.query.cursor)
        {
            $0.id
        }
        return .ok(.init(body: .json(.init(items: page, nextCursor: next))))
    }

    private func system(_ id: String) throws -> Components.Schemas.CatalogSystem {
        guard let system = state.withLock({ $0.contents.catalog.first { $0.id == id } }) else {
            throw ProblemError(404, .noSuchSystem, "This Mac doesn’t offer this system.")
        }
        return system
    }

    public func estimateMachine(_ input: Operations.EstimateMachine.Input) async throws
        -> Operations.EstimateMachine.Output
    {
        let system = try system(input.path.systemId)
        let disk = input.query.diskBytes ?? system.diskBytes?._default ?? 0
        return .ok(
            .init(
                body: .json(.init(neededBytes: min(disk, 14 << 30), availableBytes: 412 << 30, downloadBytes: 3 << 30)))
        )
    }

    public func listCreations(_ input: Operations.ListCreations.Input) async throws -> Operations.ListCreations.Output {
        let (page, next) = try Self.page(
            state.withLock { $0.contents.creations.filter { $0.state.known != .done } }, input.query.limit,
            input.query.cursor
        ) { $0.id }
        return .ok(.init(body: .json(.init(items: page, nextCursor: next))))
    }

    private func creation(_ id: String) throws -> Components.Schemas.Creation {
        guard let creation = state.withLock({ $0.contents.creations.first { $0.id == id } }) else {
            throw ProblemError(404, .noSuchCreation, "This machine isn’t being created any more.")
        }
        return creation
    }

    public func getCreation(_ input: Operations.GetCreation.Input) async throws -> Operations.GetCreation.Output {
        .ok(.init(body: .json(try creation(input.path.creationId))))
    }

    public func createMachine(_ input: Operations.CreateMachine.Input) async throws -> Operations.CreateMachine.Output {
        guard case .json(let request) = input.body else { throw ProblemError(400, .invalidRequest, "No system.") }
        let system = try system(request.systemId)
        try checkName(request.name)
        let password = request.password ?? ""
        if system.password.known == .required, password.isEmpty {
            throw ProblemError(
                400, .invalidRequest, "The machine needs a password.",
                errors: [.init(pointer: "/password", detail: "Enter a password.")])
        }
        let now = now()
        let id = state.withLock { state in
            state.jobCount += 1
            let id = "new\(state.jobCount)"
            state.contents.creations.insert(
                .init(id: id, name: request.name, systemTitle: system.title, state: .init(.running), createdAt: now),
                at: 0)
            state.requests[id] = request
            return id
        }
        return .accepted(.init(headers: .init(location: "/v1/creations/\(id)"), body: .json(try create(id))))
    }

    private func create(_ id: String) throws -> Components.Schemas.Creation {
        guard let request = state.withLock({ $0.requests[id] }) else {
            throw ProblemError(409, .creationNeedsMac, "Go on with this machine at the Mac.")
        }
        let system = try system(request.systemId)
        let job = begin(
            .init(
                kind: .create, title: "Creating", creationID: id,
                steps: [
                    Self.step(.downloading, bytes: 3 << 30), Self.step(.verifying), Self.step(.installing),
                    Self.step(.startingSystem),
                ])
        ) { contents, result in
            let machineID = "machine-\(id)"
            contents.addMachine(machineID, request, system)
            result.machineId = machineID
            guard let index = contents.creations.firstIndex(where: { $0.id == id }) else { return }
            contents.creations[index].state = .init(.done)
            contents.creations[index].machineId = machineID
        }
        state.withLock { state in
            guard let index = state.contents.creations.firstIndex(where: { $0.id == id }),
                state.contents.creations[index].state.known != .done
            else { return }
            state.contents.creations[index].state = .init(.running)
            state.contents.creations[index].problem = nil
            state.contents.creations[index].jobId = job.id
        }
        events.publish(.init(.creationChanged), .init(creationId: id))
        return try creation(id)
    }

    public func resumeCreation(_ input: Operations.ResumeCreation.Input) async throws
        -> Operations.ResumeCreation.Output
    {
        let creation = try creation(input.path.creationId)
        return .accepted(
            .init(body: .json(creation.state.known == .stopped ? try create(creation.id) : creation)))
    }

    public func deleteCreation(_ input: Operations.DeleteCreation.Input) async throws
        -> Operations.DeleteCreation.Output
    {
        let creation = try creation(input.path.creationId)
        if let job = creation.jobId { cancel(job) }
        state.withLock { state in
            state.contents.creations.removeAll { $0.id == creation.id }
            state.requests[creation.id] = nil
        }
        events.publish(.init(.creationChanged), .init(creationId: creation.id))
        return .noContent
    }

    // MARK: - Jobs

    public func listJobs(_ input: Operations.ListJobs.Input) async throws -> Operations.ListJobs.Output {
        let jobs = state.withLock { $0.contents.jobs }
            .filter { input.query.machineId == nil || $0.machineId == input.query.machineId }
        let (page, next) = try Self.page(jobs, input.query.limit, input.query.cursor) { $0.id }
        return .ok(.init(body: .json(.init(items: page, nextCursor: next))))
    }

    private func job(_ id: String) throws -> Components.Schemas.Job {
        guard let job = state.withLock({ $0.contents.jobs.first { $0.id == id } }) else {
            throw ProblemError(404, .noSuchJob, "This Mac no longer knows this work.")
        }
        return job
    }

    public func getJob(_ input: Operations.GetJob.Input) async throws -> Operations.GetJob.Output {
        let wait = input.query.wait ?? 0
        guard (0...30).contains(wait) else { throw ProblemError(400, .invalidRequest, "wait is 0 to 30 seconds.") }
        let first = try job(input.path.jobId)
        let deadline = ContinuousClock.now + .seconds(wait)
        var current = first
        while current == first, current.state.known == .running, .now < deadline {
            try await Task.sleep(for: .milliseconds(5))
            current = try job(first.id)
        }
        return .ok(.init(body: .json(current)))
    }

    public func cancelJob(_ input: Operations.CancelJob.Input) async throws -> Operations.CancelJob.Output {
        let job = try job(input.path.jobId)
        guard job.state.known == .running else { return .ok(.init(body: .json(job))) }
        guard job.creationId == nil else {
            throw ProblemError(409, .cancelDeletesMachine, "Stopping this deletes the machine.")
        }
        guard job.canCancel else { throw ProblemError(409, .notCancellable, "This can’t be stopped now.") }
        cancel(job.id)
        return .ok(.init(body: .json(try self.job(job.id))))
    }

    private func cancel(_ id: String) {
        let now = now()
        let job = state.withLock { state -> Components.Schemas.Job? in
            guard let index = state.contents.jobs.firstIndex(where: { $0.id == id && $0.state.known == .running })
            else { return nil }
            state.contents.jobs[index].state = .init(.cancelled)
            state.contents.jobs[index].canCancel = false
            state.contents.jobs[index].step = nil
            state.contents.jobs[index].updatedAt = now
            if state.contents.pace != nil { state.contents.updateActions() }
            return state.contents.jobs[index]
        }
        if let job { publish(job, isMachineChanged: true) }
    }
}

extension FakeContents {
    fileprivate mutating func addMachine(_ id: String, _ request: Schemas.NewMachine, _ system: Schemas.CatalogSystem) {
        let cpuCount = request.cpuCount ?? system.cpuCount.map { Int($0._default) } ?? 4
        let memory = request.memoryBytes ?? system.memoryBytes?._default ?? 8 << 30
        let disk = request.diskBytes ?? system.diskBytes?._default ?? 64 << 30
        machines.append(
            .init(
                summary: .init(
                    id: id, name: request.name, state: .init(request.startsWhenReady == false ? .off : .running),
                    system: system.system, systemTitle: system.title, cpuCount: cpuCount, memoryBytes: memory,
                    diskBytes: disk, isTemplate: false, actions: []),
                displays: [.init(id: 1, width: 1920, height: 1200, isPrimary: true)], keyCombinations: [],
                guest: .init(agentState: .init(.running), userName: request.userName),
                hardware: .init(sharedFolders: [], usbDevices: [])))
        settings[id] = Self.usualSettings(name: request.name, cpuCount: cpuCount, memoryBytes: memory, diskBytes: disk)
        usage[id] = .init(diskBytes: disk, usedBytes: 5 << 30)
    }
}
