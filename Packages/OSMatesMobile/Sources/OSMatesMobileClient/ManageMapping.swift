import Foundation
import OSMatesMobileDomain
import OSMatesRemoteAPI
import OSMatesRemoteProtocol

extension MachineAction {
    init(_ action: Schemas.Action) {
        self.init(
            Kind(action.kind), isAvailable: action.isAvailable,
            // A risk of a newer Mac is asked about.
            needsConfirmation: action.risk.known != .ordinary, problem: action.problem.map(MacProblem.init))
    }
}

extension MachineAction.Kind {
    init(_ kind: Schemas.ActionKind) {
        self =
            switch kind.known {
            case .start: .start
            case .startFromDisk: .startFromDisk
            case .suspend: .suspend
            case .resume: .resume
            case .restart: .restart
            case .shutDown: .shutDown
            case .forceStop: .forceStop
            case .endSession: .endSession
            case .undoSession: .undoSession
            case .takeSnapshot: .takeSnapshot
            case .takeSnapshotWithoutMemory: .takeSnapshotWithoutMemory
            case .revert: .revert
            case .deleteSnapshot: .deleteSnapshot
            case .clone: .clone
            case .rename: .rename
            case .changeSettings: .changeSettings
            case .changeNetwork: .changeNetwork
            case .growDisk: .growDisk
            case .delete: .delete
            case .openTerminal: .openTerminal
            case .acceptHostKeys: .acceptHostKeys
            case .sendFiles: .sendFiles
            case .getFiles: .getFiles
            default: .other(kind.text)
            }
    }
}

extension MacCapability {
    init?(_ capability: Schemas.Capability) {
        switch capability.known {
        case .createMachines: self = .createMachines
        case .cloneMachines: self = .cloneMachines
        case .snapshots: self = .snapshots
        case .settings: self = .settings
        case .files: self = .files
        case .terminal: self = .terminal
        case .recordings: self = .recordings
        default: return nil
        }
    }
}

// MARK: - Jobs

extension MacJob {
    init(_ job: Schemas.Job) {
        let state: State =
            switch job.state.known {
            case .running: .running
            case .succeeded: .succeeded
            case .cancelled: .cancelled
            case .failed: .failed(job.problem.map(MacProblem.init))
            case nil: .other(job.state.text)
            }
        self.init(
            id: job.id, kind: Kind(job.kind), title: job.title, state: state, machineID: job.machineId,
            creationID: job.creationId, progress: JobProgress(job.fraction, job.step), canCancel: job.canCancel,
            createdAt: job.createdAt, updatedAt: job.updatedAt)
    }
}

extension MacJob.Kind {
    init(_ kind: Schemas.JobKind) {
        self =
            switch kind.known {
            case .start: .start
            case .startFromDisk: .startFromDisk
            case .suspend: .suspend
            case .shutDown: .shutDown
            case .restart: .restart
            case .forceStop: .forceStop
            case .create: .create
            case .clone: .clone
            case .delete: .delete
            case .snapshot: .snapshot
            case .revert: .revert
            case .deleteSnapshot: .deleteSnapshot
            case .undo: .undo
            case .growDisk: .growDisk
            default: .other(kind.text)
            }
    }
}

extension JobProgress {
    init(_ fraction: Double?, _ step: Schemas.Step?) {
        self.init(fraction: fraction.map { min(max($0, 0), 1) }, step: step.map(Step.init))
    }
}

extension JobProgress.Step {
    init(_ step: Schemas.Step) {
        let kind: Kind =
            switch step.kind.known {
            case .preparing: .preparing
            case .waiting: .waiting
            case .downloading: .downloading
            case .verifying: .verifying
            case .expanding: .expanding
            case .copying: .copying
            case .installing: .installing
            case .installingDesktop: .installingDesktop
            case .installingGuestAgent: .installingGuestAgent
            case .startingSystem: .startingSystem
            case .shuttingDown: .shuttingDown
            case .saving: .saving
            case .sending: .sending
            case .receiving: .receiving
            case .finishing: .finishing
            case .stopping: .stopping
            case nil: .other(step.kind.text)
            }
        self.init(
            kind, title: step.title, doneBytes: step.doneBytes, totalBytes: step.totalBytes,
            waitsFor: step.waitsFor ?? [])
    }
}

extension Creation {
    init(_ creation: Schemas.Creation) {
        let state: State =
            switch creation.state.known {
            case .running: .running
            case .stopped: .stopped
            case .done: .done
            case nil: .other(creation.state.text)
            }
        self.init(
            id: creation.id, name: creation.name, systemTitle: creation.systemTitle, state: state,
            progress: JobProgress(creation.fraction, creation.step), problem: creation.problem.map(MacProblem.init),
            machineID: creation.machineId)
    }
}

// MARK: - Creating

extension NumberRange {
    init(_ range: Schemas.IntegerRange) {
        self.init(minimum: range.minimum, maximum: range.maximum, step: range.step, usual: range._default)
    }
}

extension CatalogSystem {
    init(_ system: Schemas.CatalogSystem) {
        self.init(
            id: system.id, title: system.title, system: GuestSystem(system.system), templateID: system.machineId,
            isTemplate: system.kind.known == .template, isAvailable: system.isAvailable,
            problem: system.problem.map(MacProblem.init), password: Password(system.password),
            takesUserName: system.takesUserName, cpuCount: system.cpuCount.map(NumberRange.init),
            memoryBytes: system.memoryBytes.map(NumberRange.init), diskBytes: system.diskBytes.map(NumberRange.init))
    }
}

extension CatalogSystem.Password {
    init(_ password: Schemas.CatalogSystem.PasswordPayload) {
        self =
            switch password.known {
            case .required: .required
            case .notAsked: .notAsked
            case .optional, nil: .optional
            }
    }
}

extension Schemas.NewMachine {
    init(_ machine: NewMachine) {
        self.init(
            systemId: machine.systemID, name: machine.name, cpuCount: machine.cpuCount,
            memoryBytes: machine.memoryBytes, diskBytes: machine.diskBytes, userName: machine.userName,
            password: machine.password)
    }
}

// MARK: - Snapshots

extension MachineSnapshot {
    init(_ snapshot: Schemas.Snapshot) {
        let contents: Contents =
            switch snapshot.contents.known {
            case .disk: .disk
            case .diskAndMemory: .diskAndMemory
            case .diskAfterPowerCut: .diskAfterPowerCut
            case nil: .other(snapshot.contents.text)
            }
        self.init(
            id: snapshot.id, title: snapshot.title, isNamed: snapshot.name != nil,
            occasion: snapshot.occasion.flatMap(MachineSnapshot.Occasion.init), createdAt: snapshot.createdAt,
            contents: contents, origin: Origin(snapshot.origin), isKept: snapshot.isKept,
            hasPicture: snapshot.hasPicture, reclaimableBytes: snapshot.reclaimableBytes)
    }
}

extension MachineSnapshot.Origin {
    init(_ origin: Schemas.Snapshot.OriginPayload) {
        self =
            switch origin.known {
            case .person: .person
            case .agent: .agent
            case .agentSession: .agentSession
            case .guest: .guest
            case .schedule: .schedule
            case .beforeRevert: .beforeRevert
            case .beforeUpdate: .beforeUpdate
            case .beforeDrivers: .beforeDrivers
            case .beforeSystemUpdate: .beforeSystemUpdate
            case .move: .move
            case nil: .other(origin.text)
            }
    }
}

extension MachineSnapshot.Occasion {
    init?(_ occasion: Schemas.SnapshotOccasion) {
        guard let kind = Kind(rawValue: occasion.kind.text) else { return nil }
        self.init(kind, occasion.subject)
    }
}

extension SavedFirst {
    init(_ saved: Schemas.SavedFirst) {
        self =
            switch saved.known {
            case .nothing: .nothing
            case .disk: .disk
            case .diskAndMemory: .diskAndMemory
            case nil: .other(saved.text)
            }
    }
}

extension Schemas.SavedFirst {
    // Back as it came, a newer Mac's word too.
    init(_ saved: SavedFirst) {
        switch saved {
        case .nothing: self.init(Known.nothing)
        case .disk: self.init(Known.disk)
        case .diskAndMemory: self.init(Known.diskAndMemory)
        case .other(let word): self.init(text: word)
        }
    }
}

extension SessionUndo {
    init(_ undo: Schemas.SessionUndo) {
        self.init(
            snapshotID: undo.snapshotId, agent: undo.agent, returnsTo: undo.returnsTo,
            savesFirst: SavedFirst(undo.savesFirst), turnsOff: undo.turnsOff, copiedFiles: undo.copiedFiles == true)
    }
}

// MARK: - Activity

extension ActivityStep {
    init(_ step: Schemas.ActivityStep) {
        let actor: Actor =
            switch step.actor.kind.known {
            case .agent: .agent
            case .person: .person
            case .osmates: .osmates
            case nil: .other
            }
        let outcome: Outcome =
            switch step.outcome.known {
            case .done: .done
            case .failed: .failed
            case .refused: .refused
            case .asked: .asked
            case nil: .other(step.outcome.text)
            }
        self.init(
            id: step.id, time: step.time, sessionID: step.sessionId, actor: actor, actorName: step.actor.name,
            action: Action(step.action), event: Event(rawValue: step.event.text),
            title: step.title, program: step.program, outcome: outcome,
            problem: step.problem.map(MacProblem.init))
    }
}

extension ActivityStep.Action {
    init(_ action: Schemas.ActivityStep.ActionPayload) {
        self =
            switch action.known {
            case .look: .look
            case .click: .click
            case ._type: .type
            case .useControl: .useControl
            case .run: .run
            case .readFile: .readFile
            case .writeFile: .writeFile
            case .copyFile: .copyFile
            case .useClipboard: .useClipboard
            case .takeSnapshot: .takeSnapshot
            case .revert: .revert
            case .power: .power
            case .changeSettings: .changeSettings
            case .changeNetwork: .changeNetwork
            case .startSession: .startSession
            case .endSession: .endSession
            case .takeControl: .takeControl
            case .returnControl: .returnControl
            case .ask: .ask
            case .answer: .answer
            case .create: .create
            case .clone: .clone
            case .delete: .delete
            case .move: .move
            case .signIn: .signIn
            case nil: .other(action.text)
            }
    }
}

extension Schemas.ActorKind {
    // Nil for an actor that no request can name.
    init?(_ actor: ActivityStep.Actor) {
        switch actor {
        case .agent: self.init(Known.agent)
        case .person: self.init(Known.person)
        case .osmates: self.init(Known.osmates)
        case .other: return nil
        }
    }
}

// MARK: - Settings

extension Setting {
    init(_ value: Value, _ editing: Schemas.Editable) {
        let changes: Editing =
            switch editing.changes.known {
            case .anyTime: .anyTime
            case .whileOff: .whileOff
            // Nothing this version knows how to change.
            case .onMac, nil: .onMac
            }
        self.init(
            value, editing: changes, isEditable: editing.isEditable && changes != .onMac,
            problem: editing.problem.map(MacProblem.init))
    }
}

extension NumberSetting {
    init(_ setting: Schemas.NumberSetting) {
        self.init(Setting(setting.value, setting.editing), range: NumberRange(setting.range))
    }
}

extension Choice {
    init(_ choice: Schemas.SettingChoice) {
        let kind: Kind =
            switch choice.kind.known {
            case .sharedWithMac: .sharedWithMac
            case .vpnCompatible: .vpnCompatible
            case .network: .network
            case .hostOnlyNetwork: .hostOnlyNetwork
            case .everything: .everything
            case .allowedSites: .allowedSites
            case .nothing: .nothing
            case nil: .other
            }
        self.init(choice.value, kind, name: choice.name ?? choice.title)
    }
}

extension ChoiceSetting {
    init(_ setting: Schemas.ChoiceSetting) {
        self.init(
            Setting(setting.value, setting.editing), choices: setting.choices.map(Choice.init))
    }
}

extension MachineSettings {
    init(_ settings: Schemas.Settings, tag: String) {
        self.init(tag: tag, name: Setting(settings.name.value, settings.name.editing))
        startsAtLogin = settings.startsAtLogin.map { Setting($0.value, $0.editing) }
        cpuCount = settings.cpuCount.map(NumberSetting.init)
        memoryBytes = settings.memoryBytes.map(NumberSetting.init)
        diskBytes = settings.diskBytes.map(NumberSetting.init)
        displayCount = settings.displayCount.map(NumberSetting.init)
        network = settings.network.map(ChoiceSetting.init)
        internetAccess = settings.internetAccess.map(ChoiceSetting.init)
        sound = settings.sound.map { Setting($0.value, $0.editing) }
    }
}
