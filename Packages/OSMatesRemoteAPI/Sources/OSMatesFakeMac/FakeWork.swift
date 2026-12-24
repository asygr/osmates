import Foundation
import OSMatesRemoteAPI
import OSMatesRemoteProtocol

// Work of the fake Mac: it says how far it is, and changes the contents once it is done.
extension FakeAPI {
    typealias JobKind = Components.Schemas.JobKind.Value1Payload
    typealias StepKind = Components.Schemas.Step.KindPayload.Value1Payload
    typealias Finish = @Sendable (inout FakeContents, inout Components.Schemas.JobResult) -> Void

    struct Work: Sendable {
        var kind: JobKind
        var title: String
        var machineID: String?
        var creationID: String?
        var steps: [Components.Schemas.Step] = [.init(kind: .init(.finishing))]
        var canCancel = false
        // The state while it goes on, in the Mac's words.
        var state: Components.Schemas.MachineState.Value1Payload?
        var stateTitle: String?
        // For the machine's activity.
        var step: (action: Components.Schemas.ActivityStep.ActionPayload.Value1Payload, title: String)?
    }

    static let ticks = 10

    func begin(_ work: Work, finish: @escaping Finish) -> Components.Schemas.Job {
        let now = now()
        let (job, pace, before) = state.withLock { state in
            state.jobCount += 1
            let job = Components.Schemas.Job(
                id: "j\(state.jobCount)", kind: .init(work.kind), title: work.title, state: .init(.running),
                machineId: work.machineID, creationId: work.creationID, fraction: 0, step: work.steps.first,
                canCancel: work.canCancel, createdAt: now, updatedAt: now)
            state.contents.jobs.insert(job, at: 0)
            var before: Components.Schemas.MachineState?
            if let index = state.contents.machines.firstIndex(where: { $0.summary.id == work.machineID }) {
                before = state.contents.machines[index].summary.state
                if let changed = work.state { state.contents.machines[index].summary.state = .init(changed) }
                state.contents.machines[index].summary.stateTitle = work.stateTitle
            }
            if let machineID = work.machineID, let step = work.step {
                state.contents.activity[machineID, default: []].insert(
                    .init(
                        id: "\(job.id)-step", time: now, actor: .init(kind: .init(.person), name: "You"),
                        action: .init(step.action), title: step.title, outcome: .init(.done)), at: 0)
            }
            if state.contents.pace != nil { state.contents.updateActions() }
            return (job, state.contents.pace, before)
        }
        guard let pace else {
            end(job.id, failingTo: before, finish: finish)
            return job
        }
        publish(job, isMachineChanged: true)
        Task { [weak self] in
            let count = work.steps.count * Self.ticks
            for tick in 1...count {
                guard (try? await Task.sleep(for: pace)) != nil, let self,
                    advance(job.id, to: Double(tick) / Double(count), of: work.steps)
                else { return }
            }
            self?.end(job.id, failingTo: before, finish: finish)
        }
        return job
    }

    // False once somebody cancelled it.
    private func advance(_ id: String, to fraction: Double, of steps: [Components.Schemas.Step]) -> Bool {
        let position = min(fraction * Double(steps.count), Double(steps.count) - 0.001)
        var step = steps[Int(position)]
        if let total = step.totalBytes {
            step.doneBytes = Int64(Double(total) * position.truncatingRemainder(dividingBy: 1))
        }
        let now = now()
        let job = state.withLock { state -> Components.Schemas.Job? in
            guard let index = state.contents.jobs.firstIndex(where: { $0.id == id && $0.state.known == .running })
            else { return nil }
            state.contents.jobs[index].fraction = fraction
            state.contents.jobs[index].step = step
            state.contents.jobs[index].updatedAt = now
            let job = state.contents.jobs[index]
            if let creation = state.contents.creations.firstIndex(where: { $0.id == job.creationId }) {
                state.contents.creations[creation].fraction = fraction
                state.contents.creations[creation].step = step
            }
            return job
        }
        guard let job else { return false }
        publish(job, isMachineChanged: false)
        return true
    }

    private func end(_ id: String, failingTo before: Components.Schemas.MachineState?, finish: Finish) {
        let now = now()
        let job = state.withLock { state -> Components.Schemas.Job? in
            guard let index = state.contents.jobs.firstIndex(where: { $0.id == id && $0.state.known == .running })
            else { return nil }
            if let machine = state.contents.machines.firstIndex(where: {
                $0.summary.id == state.contents.jobs[index].machineId
            }) {
                state.contents.machines[machine].summary.stateTitle = nil
            }
            let kind = state.contents.jobs[index].kind.known
            if let failure = kind.flatMap({ state.failures.removeValue(forKey: $0) }) {
                state.contents.jobs[index].state = .init(.failed)
                state.contents.jobs[index].problem = failure.problem
                if let id = state.contents.jobs[index].machineId, let before {
                    state.contents.change(id) { $0.summary.state = before }
                }
                stopCreation(state.contents.jobs[index].creationId, failure.problem, in: &state.contents)
            } else {
                var result = Components.Schemas.JobResult()
                finish(&state.contents, &result)
                state.contents.jobs[index].state = .init(.succeeded)
                state.contents.jobs[index].fraction = 1
                state.contents.jobs[index].step = nil
                state.contents.jobs[index].result = result
            }
            state.contents.jobs[index].canCancel = false
            state.contents.jobs[index].updatedAt = now
            if state.contents.pace != nil { state.contents.updateActions() }
            return state.contents.jobs[index]
        }
        if let job { publish(job, isMachineChanged: true) }
    }

    func stopCreation(_ id: String?, _ problem: Components.Schemas.Problem, in contents: inout FakeContents) {
        guard let index = contents.creations.firstIndex(where: { $0.id == id }) else { return }
        contents.creations[index].state = .init(.stopped)
        contents.creations[index].problem = problem
        contents.creations[index].jobId = nil
    }

    func publish(_ job: Components.Schemas.Job, isMachineChanged: Bool) {
        events.publish(.init(.jobChanged), .init(machineId: job.machineId, jobId: job.id))
        if let id = job.creationId { events.publish(.init(.creationChanged), .init(creationId: id)) }
        guard isMachineChanged else { return }
        for id in Set([job.machineId, job.result?.machineId].compactMap(\.self)) {
            let isThere = state.withLock { $0.contents.machines.contains { $0.summary.id == id } }
            events.publish(.init(isThere ? .machineChanged : .machineDeleted), .init(machineId: id))
        }
    }
}

extension FakeContents {
    mutating func change(_ machineID: String, _ body: (inout Schemas.Machine) -> Void) {
        guard let index = machines.firstIndex(where: { $0.summary.id == machineID }) else { return }
        body(&machines[index])
    }
}
