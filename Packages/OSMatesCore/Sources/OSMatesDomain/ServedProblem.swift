import Foundation

// Why something about a machine can't be done, in the document's code and this Mac's words.
public struct ServedProblem: Error, Codable, Hashable, Sendable {
    // Raw values are the document's. Its statuses are the helper's to add.
    public enum Code: String, Codable, Hashable, Sendable, CaseIterable {
        case invalidRequest, changedSinceShown, settingsChanged, editionRequired, managedOff, updatePending
        case callerNotAllowed, serviceUnavailable, internalError
        case noSuchMachine, machineBusy, machineNotAnswering, machineNotRunning, machineRunning, machinePaused
        case machineSuspended, machineOffline, machineInUse, isTemplate, insufficientSpace
        case noSuchJob, notCancellable, cancelDeletesMachine
        case macOSMachineLimit, suspensionNotRestored, suspensionUnreadable, cannotSuspend, notPaused
        case notPausedByPerson
        case machineExists, creationExists, imageUnavailable, noSuchSystem, noSuchCreation, creationNeedsMac
        case creationFailed, newTPMNeeded, moveUnavailable, noSuchTarget, notParked, arrivalsOff
        case noAgent, nothingToUndo, noPicture, noDisplay, guestUnavailable, noKeptPassword
        case noSuchSnapshot, snapshotNameInUse, snapshotFailed, memoryNotSaved, diskFragmented
        case settingNeedsMachineOff, diskNotGrowable
        case guestNotSignedIn, guestRefused, noSuchFile, outsideHome, tooLarge
        case sshOff, hostKeyChanged, tooManyTerminals
        case clipboardOff, clipboardEmpty, controlNeeded
        case noSuchRecording, noSuchMedia

        // An edit of settings that are older than the Mac's is told apart from the other stale questions by its status.
        public var name: String { self == .settingsChanged ? Self.changedSinceShown.rawValue : rawValue }
    }

    public struct Field: Codable, Hashable, Sendable {
        // A JSON Pointer into the body.
        public var pointer: String
        public var detail: String

        public init(_ pointer: String, _ detail: String) {
            self.pointer = pointer
            self.detail = detail
        }
    }

    public var code: Code
    public var title: String
    public var detail: String?
    public var kind: ProblemKind?
    public var fields: [Field]
    public var machine: VirtualMachineID?
    public var job: JobID?
    // With `hostKeyChanged`, the machine's new keys as ssh-keygen prints them.
    public var fingerprints: [String]

    public init(
        _ code: Code, _ title: String, detail: String? = nil, kind: ProblemKind? = nil, fields: [Field] = [],
        machine: VirtualMachineID? = nil, job: JobID? = nil, fingerprints: [String] = []
    ) {
        self.code = code
        self.title = title
        self.detail = detail
        self.kind = kind
        self.fields = fields
        self.machine = machine
        self.job = job
        self.fingerprints = fingerprints
    }

    public static func wrong(_ fields: [Field]) -> ServedProblem {
        ServedProblem(
            .invalidRequest, fields.count == 1 ? fields[0].detail : "The request has something wrong in it.",
            kind: .wrongInput, fields: fields)
    }
}
