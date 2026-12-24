import Foundation
import OSMatesRemoteAPI
import OSMatesRemoteProtocol

// What a machine's state allows, and why not, for a Mac whose jobs take time.
extension FakeContents {
    typealias ActionKind = Schemas.ActionKind.Value1Payload

    mutating func updateActions() {
        for index in machines.indices {
            let id = machines[index].summary.id
            let job = jobs.first { $0.machineId == id && $0.state.known == .running }
            machines[index].summary.jobIds = job.map { [$0.id] }
            machines[index].snapshotCount = snapshots[id]?.count ?? 0
            machines[index].summary.actions = actions(of: machines[index], during: job)
        }
    }

    private func actions(of machine: Schemas.Machine, during job: Schemas.Job?) -> [Schemas.Action] {
        let summary = machine.summary
        let name = summary.name
        func problem(_ code: ProblemError.Code, _ title: String) -> Schemas.Problem {
            var problem = ProblemError(409, code, title).problem
            problem.jobId = job?.id
            problem.machineId = summary.id
            return problem
        }
        let busy = job.map { problem(.machineBusy, "“\(name)” is busy: \($0.title).") }
        let state = summary.state.known
        let isOn = state == .running || state == .paused
        let isRunning = problem(.machineRunning, "“\(name)” is running. Shut it down first.")
        let isSuspended = problem(
            .machineSuspended, "“\(name)” is suspended. Start it, then shut it down, to change this.")
        let isOff = problem(.machineNotRunning, "“\(name)” isn’t running. Start it first.")
        let needsOff: Schemas.Problem? = isOn ? isRunning : state == .suspended ? isSuspended : nil
        let needsOn = isOn ? nil : isOff
        let settingNeedsOff = needsOff.map {
            problem(.settingNeedsMachineOff, isOn ? "Shut down “\(name)” to change this." : $0.title)
        }

        func action(_ kind: ActionKind, risk: Schemas.Risk.Value1Payload = .ordinary, _ why: Schemas.Problem?)
            -> Schemas.Action
        {
            let why = busy ?? why
            return .init(kind: .init(kind), isAvailable: why == nil, risk: .init(risk), problem: why)
        }
        let changes = [action(.clone, nil), action(.rename, nil)]
        guard !summary.isTemplate else { return changes + [action(.delete, risk: .confirm, nil)] }
        var actions = [
            action(.start, isOn ? problem(.machineRunning, "“\(name)” is already running.") : nil),
            action(.suspend, needsOn), action(.restart, needsOn), action(.shutDown, needsOn),
            // The way out when a machine hangs on its way down.
            .init(
                kind: .init(.forceStop), isAvailable: isOn || state == .stopping, risk: .init(.confirm),
                problem: isOn || state == .stopping ? nil : isOff),
        ]
        if state == .paused { actions.append(action(.resume, nil)) }
        if state == .suspended { actions.append(action(.startFromDisk, risk: .confirm, nil)) }
        // While a job runs too: a person can always take the machine from an agent.
        if let agent = summary.agent {
            actions.append(
                .init(
                    kind: .init(agent.isPaused ? .returnControl : .takeControl), isAvailable: true,
                    risk: .init(.ordinary)))
            actions.append(.init(kind: .init(.endSession), isAvailable: true, risk: .init(.ordinary)))
        }
        // While a job runs too, as on a Mac.
        let noGuest = state == .running ? guestProblems[summary.id]?.problem : isOff
        actions += [ActionKind.openTerminal, .acceptHostKeys, .sendFiles, .getFiles, .readClipboard, .writeClipboard]
            .map {
                .init(
                    kind: .init($0), isAvailable: noGuest == nil,
                    risk: .init($0 == .acceptHostKeys ? .confirm : .ordinary), problem: noGuest)
            }
        if undo[summary.id] != nil { actions.append(action(.undoSession, risk: .confirm, nil)) }
        return actions + changes + [
            action(.takeSnapshot, needsOn), action(.takeSnapshotWithoutMemory, nil),
            action(.revert, risk: .confirm, nil),
            action(.deleteSnapshot, risk: .confirm, nil), action(.changeSettings, nil),
            action(.changeNetwork, risk: .confirm, settingNeedsOff), action(.growDisk, settingNeedsOff),
            action(.delete, risk: .confirm, needsOff),
        ]
    }

    // The settings with what can change now.
    func editable(_ settings: Schemas.Settings, of machine: Schemas.Machine) -> Schemas.Settings {
        let name = machine.summary.name
        let state = machine.summary.state.known
        let isOff = state == .off || state == .failed
        let title =
            state == .suspended
            ? "“\(name)” is suspended. Start it, then shut it down, to change this."
            : "Shut down “\(name)” to change this."
        let problem = isOff ? nil : ProblemError(409, .settingNeedsMachineOff, title).problem
        func now(_ editing: inout Schemas.Editable) {
            guard editing.changes.known == .whileOff else { return }
            editing.isEditable = isOff
            editing.problem = problem
        }
        var settings = settings
        // The rest goes on meanwhile, as a rename does.
        if let busy = machine.summary.actions.first(where: { $0.kind.known == .changeSettings })?.problem {
            let editing = Schemas.Editable(changes: .init(.anyTime), isEditable: false, problem: busy)
            settings.startsAtLogin?.editing = editing
            settings.sound?.editing = editing
        }
        settings.cpuCount = settings.cpuCount.map { setting in
            var setting = setting
            now(&setting.editing)
            return setting
        }
        settings.memoryBytes = settings.memoryBytes.map { setting in
            var setting = setting
            now(&setting.editing)
            return setting
        }
        settings.diskBytes = settings.diskBytes.map { setting in
            var setting = setting
            now(&setting.editing)
            return setting
        }
        settings.displayCount = settings.displayCount.map { setting in
            var setting = setting
            now(&setting.editing)
            return setting
        }
        settings.network = settings.network.map { setting in
            var setting = setting
            now(&setting.editing)
            return setting
        }
        settings.internetAccess = settings.internetAccess.map { setting in
            var setting = setting
            now(&setting.editing)
            return setting
        }
        return settings
    }
}
