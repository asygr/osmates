import Foundation
import OSMatesDomain

extension ServedJob {
    // Nil for work that the document has no job for, such as a program an agent runs.
    init?(_ change: JobChange, creations: [CreationStatus]) {
        let status = change.status
        guard let kind = Kind(status.kind, arrives: change.arrives) else { return nil }
        self.init(
            id: status.id, kind: kind, title: kind.title, state: status.state, machine: change.machine,
            canCancel: status.state == .running && kind.canCancel, createdAt: status.createdAt,
            updatedAt: status.updatedAt)
        if status.state == .running {
            progress = status.progress.map { progress in
                progress.step.map { ServedProgress($0) }
                    ?? ServedProgress(kind.step, title: progress.message.description, fraction: progress.fraction)
            }
        }
        problem = status.failure.map {
            ServedProblem($0.explanation, of: status.kind, machine: change.machine, job: id)
        }
        switch status.result {
        case .machine(let made): madeMachine = made.id
        case .snapshot(let taken): snapshot = taken.id
        case .reverted(let revert): savedSnapshot = revert.savedBefore?.id
        case .roamed(let status) where change.arrives: madeMachine = status.machine == nil ? nil : change.machine
        default: break
        }
        if kind == .create {
            creation = madeMachine ?? creations.first { $0.job == status.id }?.id
        }
    }
}

extension CreationStatus {
    var job: JobID? {
        if case .inProgress(_, let job) = state { job } else { nil }
    }
}

extension ServedJob.Kind {
    init?(_ kind: JobKind, arrives: Bool = false) {
        switch kind {
        case .startMachine: self = .start
        case .startFromDisk: self = .startFromDisk
        case .suspend: self = .suspend
        case .shutDown: self = .shutDown
        case .restart: self = .restart
        case .forceStop: self = .forceStop
        case .createMachine, .resumeCreation: self = .create
        case .cloneMachine: self = .clone
        case .deleteMachine: self = .delete
        case .snapshot: self = .snapshot
        case .revert: self = .revert
        case .deleteSnapshot: self = .deleteSnapshot
        case .undoSession: self = .undo
        case .signIn: self = .signIn
        case .growDisk: self = .growDisk
        case .compactDisk: self = .compactDisk
        case .moveMachine, .sendMachine: self = .move
        case .roam: self = arrives ? .receive : .move
        case .updateMacOS, .updateFirmware, .updateAndroid: self = .update
        case .execute, .run, .transfer, .clipboard, .installApp, .workspacePush, .workspaceDiff, .exportDisk,
            .moveImageCache,
            .pushTemplate, .pullTemplate:
            return nil
        }
    }

    var title: String {
        switch self {
        case .start: "Starting"
        case .startFromDisk: "Starting From the Disk"
        case .suspend: "Suspending"
        case .shutDown: "Shutting Down"
        case .restart: "Restarting"
        case .forceStop: "Stopping"
        case .create: "Creating"
        case .clone: "Cloning"
        case .delete: "Deleting"
        case .snapshot: "Taking a Snapshot"
        case .revert: "Reverting"
        case .deleteSnapshot: "Deleting a Snapshot"
        case .undo: "Undoing the Agent’s Session"
        case .growDisk: "Making the Disk Larger"
        case .compactDisk: "Compacting the Disk"
        case .signIn: "Signing In"
        case .move: "Moving"
        case .receive: "Arriving"
        case .update: "Updating"
        }
    }

    // The step while the job says none.
    var step: ServedProgress.Kind {
        switch self {
        case .start, .startFromDisk: .startingSystem
        case .shutDown, .restart: .shuttingDown
        case .forceStop: .stopping
        case .suspend, .snapshot, .undo, .revert: .saving
        case .clone, .compactDisk: .copying
        case .move: .sending
        case .receive: .receiving
        case .update: .installing
        case .create, .delete, .deleteSnapshot, .growDisk, .signIn: .preparing
        }
    }

    // Those that stop where they are and leave the machine as it was.
    var canCancel: Bool {
        switch self {
        case .start, .compactDisk, .move, .receive: true
        default: false
        }
    }
}
