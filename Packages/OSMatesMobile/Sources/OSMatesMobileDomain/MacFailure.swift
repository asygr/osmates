import Foundation

// A refusal. The apps word it by its code, as the Mac's words are English.
public struct MacProblem: Hashable, Sendable, Codable {
    public static let noSuchMachine = "noSuchMachine"
    public static let machineNotRunning = "machineNotRunning"
    public static let noDisplay = "noDisplay"
    public static let tooManyViews = "tooManyViews"
    public static let serviceUnavailable = "serviceUnavailable"
    public static let noSuchJob = "noSuchJob"
    public static let noSuchOperation = "noSuchOperation"
    public static let changedSinceShown = "changedSinceShown"
    public static let newTPMNeeded = "newTPMNeeded"
    public static let diskFragmented = "diskFragmented"
    public static let machineExists = "machineExists"
    public static let settingNeedsMachineOff = "settingNeedsMachineOff"
    public static let idempotencyKeyInUse = "idempotencyKeyInUse"
    public static let noSuchQuestion = "noSuchQuestion"
    public static let questionClosed = "questionClosed"
    public static let questionExpired = "questionExpired"
    public static let questionChanged = "questionChanged"
    public static let machineBusy = "machineBusy"
    public static let machinePaused = "machinePaused"
    public static let machineSuspended = "machineSuspended"
    public static let machineOffline = "machineOffline"
    public static let insufficientSpace = "insufficientSpace"
    public static let guestUnavailable = "guestUnavailable"
    public static let guestNotSignedIn = "guestNotSignedIn"
    public static let guestRefused = "guestRefused"
    public static let noSuchFile = "noSuchFile"
    public static let outsideHome = "outsideHome"
    public static let tooLarge = "tooLarge"
    public static let sshOff = "sshOff"
    public static let hostKeyChanged = "hostKeyChanged"
    public static let tooManyTerminals = "tooManyTerminals"
    // A Watch may ask for less than its iPhone.
    public static let callerNotAllowed = "callerNotAllowed"
    public static let managedOff = "managedOff"
    public static let turnedOff = "turnedOff"
    public static let noSuchRecording = "noSuchRecording"
    public static let noSuchMedia = "noSuchMedia"
    public static let keyInUse = "keyInUse"
    public static let notAnIPhone = "notAnIPhone"

    // What in the request is wrong, by a JSON pointer.
    public struct Field: Hashable, Sendable, Codable {
        public var pointer: String
        public var detail: String

        public init(pointer: String, detail: String) {
            self.pointer = pointer
            self.detail = detail
        }
    }

    // The Mac can say something else a moment later.
    private static let temporary: Set = ["auditUnavailable", serviceUnavailable, "tooManyRequests"]
    public var isTemporary: Bool { Self.temporary.contains(code) }

    public var code: String
    public var title: String
    public var detail: String?
    public var fields: [Field]
    // With `hostKeyChanged`, the machine's new ones.
    public var fingerprints: [String]

    public init(
        code: String, title: String, detail: String? = nil, fields: [Field] = [], fingerprints: [String] = []
    ) {
        self.code = code
        self.title = title
        self.detail = detail
        self.fields = fields
        self.fingerprints = fingerprints
    }
}

public enum KeyFailure: Error, Hashable, Sendable, Codable {
    // They were here once and a Mac still knows them.
    case lost
    // Before the first unlock after a restart.
    case locked
    // The person was asked for Face ID, Touch ID or the passcode, and didn't go on.
    case cancelled
    case unavailable
}

// Why a Mac can't be used now.
public enum MacFailure: Error, Hashable, Sendable, Codable {
    case noNetwork
    case localNetworkDenied
    case unreachable
    // Something else answers at its addresses.
    case otherComputer
    // The Mac showed its key and the connection ended. One time means nothing.
    case endedAfterKey
    case maybeRemoved
    case removed
    case macTooOld
    case appTooOld
    case keys(KeyFailure)
    // The Mac knows no key of this device that needs the person, as when it had no passcode.
    case cannotConfirm
    case refused(MacProblem)

    // Nothing gets better by trying again without the person.
    public var isFinal: Bool { self == .removed || self == .keys(.lost) }

    // Whether what was asked for was done isn't known yet.
    public var isWithoutAnswer: Bool {
        switch self {
        case .noNetwork, .unreachable, .endedAfterKey: true
        // An earlier try with the same key arrived, and the Mac is still at it.
        case .refused(let problem): problem.code == MacProblem.idempotencyKeyInUse
        default: false
        }
    }

    public func isRefusal(_ code: String) -> Bool {
        if case .refused(let problem) = self { problem.code == code } else { false }
    }
}

public enum PairingFailure: Error, Hashable, Sendable, Codable {
    case notAPairingCode
    case notAnAddress
    // No window for this method is open on the Mac.
    case closed
    // Another device is asking, or this one asked too often.
    case busy
    // The code is an older one.
    case codeOutOfDate
    case refused
    case expired
    // The person saw other digits here than on the Mac.
    case otherDigits
    // The list of Macs can't be written.
    case notSaved
    case mac(MacFailure)
}

extension MacFailure {
    // Without the person.
    public var isWorthAnotherTry: Bool {
        switch self {
        case .refused(let problem): problem.code == MacProblem.serviceUnavailable
        case .removed, .macTooOld, .appTooOld, .keys, .cannotConfirm: false
        case .noNetwork, .localNetworkDenied, .unreachable, .otherComputer, .endedAfterKey, .maybeRemoved: true
        }
    }
}
