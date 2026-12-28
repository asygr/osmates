import Foundation
import OSMatesDomain

// This Mac's refusals and failures in the document's codes.
extension ServedProblem {
    // `fallback` is for one the document has no word of its own for.
    init(
        _ explanation: Explanation, else fallback: Code = .internalError, machine: VirtualMachineID? = nil,
        job: JobID? = nil
    ) {
        let known = explanation.code.flatMap(ServiceError.EncodedCase.init(rawValue:)).flatMap(Self.code)
        let code = known ?? (explanation.kind == .wrongInput ? .invalidRequest : fallback)
        let title = explanation.problem.description
        self.init(
            code, title.isEmpty ? "This didn’t work." : title, detail: explanation.suggestion, kind: explanation.kind,
            fields: code == .invalidRequest ? [Field("", title)] : [], machine: machine, job: job)
    }

    // A failed job's. A guest that doesn't turn off is one that doesn't answer.
    init(_ explanation: Explanation, of kind: JobKind, machine: VirtualMachineID?, job: JobID? = nil) {
        let fallback: Code =
            switch kind {
            case .shutDown, .restart, .forceStop, .startMachine, .startFromDisk, .suspend: .machineNotAnswering
            case .snapshot, .revert, .deleteSnapshot, .undoSession: .snapshotFailed
            case .createMachine, .resumeCreation: .creationFailed
            case .sendMachine, .roam: .moveUnavailable
            case .signIn: .guestUnavailable
            default: .internalError
            }
        self.init(explanation, else: fallback, machine: machine, job: job)
    }

    private static func code(_ error: ServiceError.EncodedCase) -> Code? {
        switch error {
        case .unknownMachine, .noSuchMachine, .ambiguousMachine: .noSuchMachine
        case .machineRunning, .alreadyRunning, .compactingRunningMachine, .diskGrowsWhileStopped: .machineRunning
        case .machineNotRunning: .machineNotRunning
        case .machinePaused: .machinePaused
        case .notPaused: .notPaused
        case .notPausedByPerson: .notPausedByPerson
        case .machineSuspended: .machineSuspended
        case .machineOffline: .machineOffline
        case .machineInUse, .otherBuild, .previousWorkerRunning, .machineIdentifierInUse: .machineInUse
        case .machineStopping, .machineBeingMoved, .machineBeingReverted, .machineBeingDeleted, .diskBeingCompacted,
            .diskBeingGrown:
            .machineBusy
        case .workerNotReady, .workerNotAnswering: .machineNotAnswering
        case .cannotSuspend: .cannotSuspend
        case .suspensionUnreadable: .suspensionUnreadable
        case .suspensionNotRestored: .suspensionNotRestored
        case .insufficientSpace, .volumeFilled: .insufficientSpace
        case .macOSMachineLimit: .macOSMachineLimit
        case .machineIsTemplate: .isTemplate
        case .machineExists: .machineExists
        case .creationExists: .creationExists
        case .invalidMachineName, .machineRequestRefused, .settingOutOfRange, .notTypeable: .invalidRequest
        case .unknownImage: .noSuchSystem
        case .imageUnavailable, .imageChanged, .restoreImageRefused: .imageUnavailable
        case .installationFileNeeded, .installationMediaRefused, .androidImageRefused: .creationNeedsMac
        case .androidUpdateRefused: .invalidRequest
        case .tpmChoiceRequired: .newTPMNeeded
        case .snapshotNameInUse: .snapshotNameInUse
        case .noSuchSnapshot, .ambiguousSnapshot: .noSuchSnapshot
        case .snapshotFailed: .snapshotFailed
        case .memoryNotSaved: .memoryNotSaved
        case .fragmentedDiskWhileRunning: .diskFragmented
        case .sessionSnapshotChanged: .changedSinceShown
        case .settingNeedsStoppedMachine: .settingNeedsMachineOff
        case .diskNotGrowable, .diskLayoutNotGrowable, .diskGrowthNeedsClones: .diskNotGrowable
        case .guestAgentUnavailable, .guestAgentNeverAnswered, .guestAgentSilent, .guestFeatureUnavailable:
            .guestUnavailable
        case .guestNotSignedIn: .guestNotSignedIn
        case .sshUnavailable: .sshOff
        case .sshHostKeyChanged: .hostKeyChanged
        case .clipboardWithheld, .clipboardLeftOut: .clipboardEmpty
        case .clipboardNotOnThisGuest: .clipboardOff
        case .displayUnavailable: .noDisplay
        case .noPassword: .noKeptPassword
        case .editionRequired: .editionRequired
        case .managedByOrganization: .managedOff
        case .updatePending: .updatePending
        case .noSuchJob: .noSuchJob
        case .auditUnavailable: .serviceUnavailable
        case .roaming: .moveUnavailable
        default: nil
        }
    }
}
