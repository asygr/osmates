import Foundation
import OSMatesDomain
import OSMatesRemoteAPI
import OSMatesRemoteProtocol

// osmatesd's words for machines in the document's types.

typealias Schemas = Components.Schemas

extension ProblemError {
    init(_ problem: ServedProblem) {
        let code = Code(rawValue: problem.code.name) ?? .internalError
        self.init(
            Self.status(of: problem.code), code, problem.title,
            fields: problem.code == .serviceUnavailable ? [(.retryAfter, "5")] : [],
            errors: problem.fields.map { .init(pointer: $0.pointer, detail: $0.detail) })
        detail = problem.detail
        kind = problem.kind.map { .init(text: $0.rawValue) }
        machineID = problem.machine?.description
        jobID = problem.job?.description
        fingerprints = problem.fingerprints
    }

    private static func status(of code: ServedProblem.Code) -> Int {
        switch code {
        case .invalidRequest: 400
        case .noSuchMachine, .noSuchJob, .noSuchSystem, .noSuchCreation, .noSuchTarget, .noSuchSnapshot,
            .callerNotAllowed, .nothingToUndo, .noPicture, .noSuchFile, .noSuchRecording, .noSuchMedia:
            404
        case .tooLarge: 413
        case .settingsChanged: 412
        case .internalError: 500
        case .serviceUnavailable: 503
        case .machineNotAnswering: 504
        default: 409
        }
    }
}

extension Schemas.Problem {
    init(_ problem: ServedProblem) { self = ProblemError(problem).problem }
}

extension ServedAction.Kind {
    // The operation behind it, whose rule says who may and whether with a confirmation.
    var operation: String {
        switch self {
        case .open: Operations.OpenView.id
        case .start: Operations.StartMachine.id
        case .startFromDisk: Operations.StartMachineFromDisk.id
        case .suspend: Operations.SuspendMachine.id
        case .resume: Operations.ResumeMachine.id
        case .restart: Operations.RestartMachine.id
        case .shutDown: Operations.ShutDownMachine.id
        case .forceStop: Operations.ForceStopMachine.id
        case .takeControl: Operations.TakeControl.id
        case .returnControl: Operations.ReturnControl.id
        case .endSession: Operations.EndAgentSession.id
        case .undoSession: Operations.UndoAgentSession.id
        case .takeSnapshot, .takeSnapshotWithoutMemory: Operations.TakeSnapshot.id
        case .revert: Operations.RevertSnapshot.id
        case .deleteSnapshot: Operations.DeleteSnapshot.id
        case .clone: Operations.CloneMachine.id
        case .rename, .changeSettings: Operations.UpdateSettings.id
        case .changeNetwork: Operations.ChangeNetwork.id
        case .growDisk: Operations.GrowDisk.id
        case .delete: Operations.DeleteMachine.id
        case .move: Operations.MoveMachine.id
        case .takeBack: Operations.TakeMachineBack.id
        case .openTerminal: Operations.OpenTerminal.id
        case .acceptHostKeys: Operations.AcceptHostKeys.id
        case .sendFiles: Operations.UploadFile.id
        case .getFiles: Operations.DownloadFile.id
        case .readClipboard: Operations.GetClipboard.id
        case .writeClipboard: Operations.SetClipboard.id
        }
    }
}

extension Schemas.Action {
    // Nil for one this caller could never take.
    init?(_ action: ServedAction, for caller: OperationRule.Caller) {
        guard let rule = OperationRule.all[action.kind.operation], rule.allows(caller) else { return nil }
        self.init(
            kind: .init(text: action.kind.rawValue), isAvailable: action.problem == nil,
            risk: .init(rule.risk == .confirm ? .confirm : .ordinary), problem: action.problem.map { .init($0) })
    }
}

extension Schemas.AgentHold {
    init(_ agent: ServedSummary.Agent) {
        self.init(
            name: GuestText.printable(agent.name), isPaused: agent.isPaused, sessionId: agent.sessionID,
            since: agent.since)
    }
}

extension Schemas.MachineSummary {
    init(_ machine: ServedSummary, for caller: OperationRule.Caller) {
        self.init(
            id: machine.id.description, name: machine.name, state: .init(text: machine.state.rawValue),
            stateDetail: machine.stateDetail.map { .init($0) }, stateProblem: machine.stateProblem.map { .init($0) },
            system: machine.system.map { .init(text: $0.rawValue) }, systemTitle: machine.systemTitle,
            cpuCount: machine.cpuCount, memoryBytes: machine.memorySize.map { .init(clamping: $0) },
            diskBytes: machine.diskSize.map { .init(clamping: $0) }, isTemplate: machine.isTemplate,
            isTemporary: machine.isTemporary, agent: machine.agent.map { .init($0) },
            jobIds: machine.jobs.map(\.description), place: machine.place.map { .init($0) },
            actions: machine.actions.compactMap { .init($0, for: caller) })
    }
}

extension Schemas.StateDetail {
    init(_ detail: ServedSummary.StateDetail) {
        self.init(
            kind: .init(text: detail.kind.rawValue), title: detail.title, percent: detail.percent,
            waitsFor: detail.waitsFor.isEmpty ? nil : detail.waitsFor)
    }
}

extension Schemas.Place {
    init(_ place: ServedSummary.Place) {
        self.init(
            kind: .init(text: place.kind.rawValue), title: place.title, macName: place.macName,
            storeName: place.storeName, since: place.since)
    }
}

extension Schemas.Machine {
    init(_ machine: ServedMachine, for caller: OperationRule.Caller) {
        self.init(
            summary: .init(machine.summary, for: caller),
            displays: machine.displays.map {
                .init(id: $0.number, width: $0.width, height: $0.height, isPrimary: $0.isPrimary)
            },
            keyCombinations: Self.keys(of: machine),
            guest: .init(
                agentState: .init(text: machine.guest.agent.rawValue),
                userName: machine.guest.userName.map { GuestText.printable($0) }, isLocked: machine.guest.isLocked,
                version: machine.guest.version.map { GuestText.printable($0) },
                growth: machine.guest.growth.map { .init($0) }),
            hardware: .init(
                sharedFolders: machine.hardware.folders.map { .init(name: $0.name, isReadOnly: $0.isReadOnly) },
                usbDevices: machine.hardware.usbDevices.map { .init(name: $0.name, isAttached: $0.isAttached) },
                camera: machine.hardware.camera, microphone: machine.hardware.microphone,
                secureBoot: machine.hardware.secureBoot, tpm: machine.hardware.tpm,
                nestedVirtualization: machine.hardware.nestedVirtualization),
            snapshotCount: machine.snapshotCount, lastStep: machine.lastStep.map { .init($0) },
            forceStopWarning: machine.forceStopWarning.map { .init(text: $0.rawValue) })
    }

    private static func keys(of machine: ServedMachine) -> [Schemas.KeyCombination] {
        let system = machine.summary.system.map { system -> GuestOperatingSystem in
            switch system {
            case .linux: .linux
            case .macOS: .macOS
            case .windows: .windows
            case .freeBSD: .freeBSD
            case .android: .android
            }
        }
        return SendKeys.groups(for: system, keyboard: machine.hasEveryKey ? .everyKey : .framework).joined()
            .map { keys in
                let stroke = keys.keystroke
                let pressed = KeyModifier.allCases.filter(stroke.modifiers.contains).map(\.key) + [stroke.key]
                return .init(title: WebSendKeys.title(keys), usages: pressed.map { Int(KeyboardUsage.of($0)) })
            }
    }
}

extension Schemas.ActivityStep {
    init(_ step: ServedStep) {
        self.init(
            id: String(step.id), time: step.time, sessionId: step.sessionID,
            actor: .init(kind: .init(text: step.actor.rawValue), name: GuestText.printable(step.actorName)),
            action: .init(text: step.event.action.rawValue), event: .init(text: step.event.rawValue),
            title: step.event.title, outcome: .init(text: step.outcome.rawValue))
    }
}

extension Schemas.Usage {
    init(_ usage: ServedUsage) {
        self.init(
            diskBytes: .init(clamping: usage.disk), usedBytes: .init(clamping: usage.used),
            snapshotBytes: usage.snapshots.map { .init(clamping: $0) })
    }
}

extension Schemas.IntegerRange {
    init(_ range: ServedRange) {
        self.init(
            minimum: .init(clamping: range.minimum), maximum: .init(clamping: range.maximum),
            step: .init(clamping: range.step), _default: .init(clamping: range.usual))
    }
}

extension Schemas.CatalogSystem {
    init(_ system: ServedSystem) {
        self.init(
            id: system.id, title: system.title, system: .init(text: system.system.rawValue),
            kind: .init(text: system.kind.rawValue), machineId: system.machine?.description,
            isAvailable: system.problem == nil, problem: system.problem.map { .init($0) },
            password: .init(text: system.password.rawValue), takesUserName: system.takesUserName,
            cpuCount: system.cpuCount.map { .init($0) }, memoryBytes: system.memorySize.map { .init($0) },
            diskBytes: system.diskSize.map { .init($0) })
    }
}

extension Schemas.Estimate {
    init(_ estimate: ServedEstimate) {
        self.init(
            neededBytes: .init(clamping: estimate.needed), availableBytes: .init(clamping: estimate.available),
            downloadBytes: .init(clamping: estimate.download))
    }
}

extension Schemas.Step {
    init(_ progress: ServedProgress) {
        self.init(
            kind: .init(text: progress.kind.rawValue), title: progress.title,
            doneBytes: progress.done.map { .init(clamping: $0) },
            totalBytes: progress.total.map { .init(clamping: $0) },
            waitsFor: progress.waitsFor.isEmpty ? nil : progress.waitsFor)
    }
}

extension ServedProgress {
    // The document's 0 to 1, whatever the work counted.
    fileprivate var share: Double? { fraction.map { min(max($0, 0), 1) } }
}

extension Schemas.Creation {
    init(_ creation: ServedCreation) {
        self.init(
            id: creation.id.description, name: creation.name, systemTitle: creation.systemTitle,
            state: .init(text: creation.state.rawValue), jobId: creation.job?.description,
            step: creation.progress.map { .init($0) }, fraction: creation.progress?.share,
            problem: creation.problem.map { .init($0) },
            machineId: creation.state == .done ? creation.id.description : nil, createdAt: creation.createdAt)
    }
}

extension Schemas.Job {
    init(_ job: ServedJob) {
        self.init(
            id: job.id.description, kind: .init(text: job.kind.rawValue), title: job.title,
            state: .init(text: job.state.rawValue), machineId: job.machine?.description,
            creationId: job.creation?.description, fraction: job.progress?.share,
            step: job.progress.map { .init($0) }, canCancel: job.canCancel, problem: job.problem.map { .init($0) },
            result: job.state == .succeeded
                ? .init(
                    machineId: job.madeMachine?.description, snapshotId: job.snapshot?.uuidString,
                    savedSnapshotId: job.savedSnapshot?.uuidString) : nil,
            createdAt: job.createdAt, updatedAt: job.updatedAt)
    }
}

extension Schemas.MoveTarget {
    init(_ target: ServedMoveTarget) {
        self.init(
            macId: target.mac, name: target.name, isAvailable: target.problem == nil,
            problem: target.problem.map { .init($0) }, bytesToSend: target.bytes.map { .init(clamping: $0) })
    }
}

extension Schemas.SessionUndo {
    init(_ undo: ServedUndo) {
        self.init(
            snapshotId: undo.snapshot.uuidString, agent: GuestText.printable(undo.agent), sessionId: undo.sessionID,
            returnsTo: undo.returnsTo, savesFirst: .init(text: undo.savesFirst.rawValue), turnsOff: undo.turnsOff)
    }
}

extension Schemas.Snapshot {
    init(_ snapshot: ServedSnapshot) {
        self.init(
            id: snapshot.id.uuidString, name: snapshot.name.map { GuestText.printable($0) },
            title: GuestText.printable(snapshot.title),
            occasion: snapshot.occasion.map {
                .init(kind: .init(text: $0.kind.rawValue), subject: $0.subject.map { GuestText.printable($0) })
            }, createdAt: snapshot.createdAt,
            contents: .init(text: snapshot.contents.rawValue), origin: .init(text: snapshot.origin.rawValue),
            isKept: snapshot.isKept, hasPicture: snapshot.hasPicture,
            reclaimableBytes: snapshot.reclaimable.map { .init(clamping: $0) })
    }
}

extension Schemas.Settings {
    init(_ settings: ServedSettings) {
        self.init(
            name: .init(value: settings.name.value, editing: .init(settings.name.editing)),
            startsAtLogin: settings.startsAtLogin.map { .init($0) }, cpuCount: settings.cpuCount.map { .init($0) },
            memoryBytes: settings.memorySize.map { .init($0) }, diskBytes: settings.diskSize.map { .init($0) },
            displayCount: settings.displayCount.map { .init($0) }, network: settings.network.map { .init($0) },
            internetAccess: settings.internetAccess.map { .init($0) }, sound: settings.sound.map { .init($0) })
    }
}

extension Schemas.Editable {
    init(_ editing: ServedEditing) {
        self.init(
            changes: .init(text: editing.changes.rawValue), isEditable: editing.problem == nil,
            problem: editing.problem.map { .init($0) })
    }
}

extension Schemas.SwitchSetting {
    init(_ setting: ServedSettings.Switch) { self.init(value: setting.isOn, editing: .init(setting.editing)) }
}

extension Schemas.NumberSetting {
    init(_ setting: ServedSettings.Number) {
        self.init(value: .init(clamping: setting.value), range: .init(setting.range), editing: .init(setting.editing))
    }
}

extension Schemas.ChoiceSetting {
    init(_ setting: ServedSettings.Choice) {
        self.init(
            value: setting.value,
            choices: setting.options.map {
                .init(value: $0.value, kind: .init(text: $0.kind.rawValue), name: $0.name, title: $0.title)
            },
            editing: .init(setting.editing))
    }
}

// MARK: - What a device sends

extension FieldCheck {
    mutating func size(_ bytes: Int64?, _ pointer: String) -> UInt64? {
        guard let bytes else { return nil }
        if bytes < 0 { fails(pointer, "Not below 0.") }
        return UInt64(clamping: bytes)
    }

    mutating func snapshotName(_ name: String, _ pointer: String) {
        guard (1...SnapshotRecord.maximumNameLength).contains(name.unicodeScalars.count),
            GuestText.printable(name) == name
        else { return fails(pointer, "1 to \(SnapshotRecord.maximumNameLength) printable characters.") }
    }

    mutating func text(_ text: String?, _ pointer: String, atMost length: Int) {
        if let text, text.unicodeScalars.count > length { fails(pointer, "At most \(length) characters.") }
    }
}

extension MachineOrder.NewMachine {
    init(_ body: Schemas.NewMachine) throws {
        var check = FieldCheck()
        check.name(body.name, "/name")
        check.text(body.userName, "/userName", atMost: 32)
        check.text(body.password, "/password", atMost: 256)
        let memory = check.size(body.memoryBytes, "/memoryBytes")
        let disk = check.size(body.diskBytes, "/diskBytes")
        try check.finish()
        self.init(
            system: body.systemId, name: body.name, cpuCount: body.cpuCount, memorySize: memory, diskSize: disk,
            userName: body.userName, password: body.password, volume: body.volumeId,
            startsWhenReady: body.startsWhenReady ?? true)
    }
}

extension ServedSettingsPatch {
    init(_ body: Schemas.SettingsPatch) throws {
        var check = FieldCheck()
        if let name = body.name { check.name(name, "/name") }
        let memory = check.size(body.memoryBytes, "/memoryBytes")
        try check.finish()
        self.init(
            name: body.name, startsAtLogin: body.startsAtLogin, cpuCount: body.cpuCount, memorySize: memory,
            displayCount: body.displayCount, sound: body.sound)
        guard !isEmpty else { throw ProblemError(400, .invalidRequest, "The request changes no setting.") }
    }
}
