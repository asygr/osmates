import Foundation

public struct QuestionReference: Hashable, Sendable, Codable {
    public var macID: String
    public var questionID: String

    public init(macID: String, questionID: String) {
        self.macID = macID
        self.questionID = questionID
    }
}

// Something with the Mac's words for it. The value is the Mac's, and may be one this version doesn't know.
public struct QuestionOffer: Hashable, Sendable, Codable, Identifiable {
    public static let session = "session"

    public var id: String
    public var title: String

    public init(_ id: String, _ title: String) {
        self.id = id
        self.title = title
    }
}

public struct SharedFolder: Hashable, Sendable {
    public var path: String
    public var isReadOnly: Bool

    public init(path: String, isReadOnly: Bool) {
        self.path = path
        self.isReadOnly = isReadOnly
    }
}

// The program that asks, and how sure the Mac is of its name.
public struct Asker: Hashable, Sendable {
    public enum Identity: Hashable, Sendable {
        case signed(by: String?)
        case apple, adHoc, unsigned, unidentified, guest, remote
        // One this version doesn't know.
        case unknown
    }

    public var name: String
    public var identity: Identity
    // What it calls itself, when that differs.
    public var reportedName: String?
    // The Mac it runs on, when it isn't the one that asks.
    public var device: String?

    public init(name: String, identity: Identity, reportedName: String? = nil, device: String? = nil) {
        self.name = name
        self.identity = identity
        self.reportedName = reportedName
        self.device = device
    }
}

// What a person answers. Don't Allow names nothing.
public struct QuestionAnswer: Hashable, Sendable, Codable {
    public static let deny = QuestionAnswer(isAllowed: false)

    public var isAllowed: Bool
    public var scopes: Set<String>
    public var duration: String?

    public init(isAllowed: Bool, scopes: Set<String> = [], duration: String? = nil) {
        self.isAllowed = isAllowed
        self.scopes = scopes
        self.duration = duration
    }
}

public struct QuestionClosing: Hashable, Sendable {
    public enum Reason: Hashable, Sendable {
        case allowed, denied, expired, withdrawn, replaced
        // One this version doesn't know.
        case other
    }

    public enum Closer: Hashable, Sendable { case thisDevice, otherDevice, mac }

    public var reason: Reason
    public var at: Date
    public var by: Closer
    // Of a question somebody answered, when the Mac says it.
    public var decision: QuestionAnswer?

    public init(_ reason: Reason, at: Date, by: Closer, decision: QuestionAnswer? = nil) {
        self.reason = reason
        self.at = at
        self.by = by
        self.decision = decision
    }
}

public struct AgentQuestion: Hashable, Sendable, Identifiable {
    // What an Allow gives.
    public enum Subject: Hashable, Sendable {
        case useMachine(Access)
        case createMachines(Access)
        case useAgain([Restored])
        case copyFile(Copy)
        case readFile(path: String, purpose: String)
        case deleteMachine(snapshotCount: Int)
        case forwardPorts([Forward])
        case reachAddress(Destination)
        // One of a later Mac: the summary is all there is.
        case other

        // Whether a page can show all of it.
        public var isKnown: Bool {
            switch self {
            case .other: false
            case .copyFile(let copy): copy.isToMac != nil
            default: true
            }
        }
    }

    public struct Access: Hashable, Sendable {
        public var needed: [QuestionOffer]
        // What the person may add.
        public var offered: [QuestionOffer]
        public var administrator: String?
        public var folders: [SharedFolder]

        public init(
            needed: [QuestionOffer], offered: [QuestionOffer] = [], administrator: String? = nil,
            folders: [SharedFolder] = []
        ) {
            self.needed = needed
            self.offered = offered
            self.administrator = administrator
            self.folders = folders
        }
    }

    public struct Restored: Hashable, Sendable {
        public var machineName: String?
        public var scopes: [QuestionOffer]
        public var folders: [SharedFolder]
        public var duration: String?

        public init(
            machineName: String?, scopes: [QuestionOffer], folders: [SharedFolder] = [], duration: String? = nil
        ) {
            self.machineName = machineName
            self.scopes = scopes
            self.folders = folders
            self.duration = duration
        }
    }

    public struct Copy: Hashable, Sendable {
        // Nil for a direction this version doesn't know.
        public var isToMac: Bool?
        public var macPath: String
        public var guestPath: String
        // What an Allow with a duration covers.
        public var folder: String?

        public init(isToMac: Bool?, macPath: String, guestPath: String, folder: String? = nil) {
            self.isToMac = isToMac
            self.macPath = macPath
            self.guestPath = guestPath
            self.folder = folder
        }
    }

    public struct Forward: Hashable, Sendable {
        public var transport: String
        public var macPort: Int
        public var guestAddress: String?
        public var guestPort: Int

        public init(transport: String, macPort: Int, guestAddress: String? = nil, guestPort: Int) {
            self.transport = transport
            self.macPort = macPort
            self.guestAddress = guestAddress
            self.guestPort = guestPort
        }
    }

    public struct Destination: Hashable, Sendable {
        public var address: String
        public var transport: String?
        public var ports: String?
        public var reason: String?

        public init(address: String, transport: String? = nil, ports: String? = nil, reason: String? = nil) {
            self.address = address
            self.transport = transport
            self.ports = ports
            self.reason = reason
        }
    }

    public var id: String
    public var macID: String
    public var title: String
    // Everything an Allow gives, in the Mac's words.
    public var summary: String
    public var asker: Asker
    public var machineID: String?
    public var machineName: String?
    public var subject: Subject
    public var durations: [QuestionOffer]
    // False for a question this version can't show in full. It can still be refused here.
    public var canBeAllowedHere: Bool
    // The one Allow that needs no proof of the person.
    public var quickAllow: QuestionAnswer?
    public var askedAt: Date
    public var expiresAt: Date
    // As the Mac signed it for this device. An answer names it.
    public var token: String
    public var closing: QuestionClosing?

    public init(
        id: String, macID: String, title: String, summary: String, asker: Asker, machineID: String? = nil,
        machineName: String? = nil, subject: Subject, durations: [QuestionOffer] = [], canBeAllowedHere: Bool = true,
        quickAllow: QuestionAnswer? = nil, askedAt: Date, expiresAt: Date, token: String = "",
        closing: QuestionClosing? = nil
    ) {
        self.id = id
        self.macID = macID
        self.title = title
        self.summary = summary
        self.asker = asker
        self.machineID = machineID
        self.machineName = machineName
        self.subject = subject
        self.durations = durations
        self.canBeAllowedHere = canBeAllowedHere
        self.quickAllow = quickAllow
        self.askedAt = askedAt
        self.expiresAt = expiresAt
        self.token = token
        self.closing = closing
    }

    public var reference: QuestionReference { QuestionReference(macID: macID, questionID: id) }

    // By this device's clock, for a question whose Mac can't be asked. A Mac that is connected says it by itself.
    public func isWaiting(at now: Date) -> Bool { closing == nil && now < expiresAt }

    // What an Allow gave, in the Mac's words. Empty for one that has no parts to choose from.
    public var allowedScopes: [QuestionOffer] {
        guard let allowed, let access else { return [] }
        return (access.needed + access.offered).filter { allowed.scopes.contains($0.id) }
    }

    // How long the Allow is for. Nil when it was for one act, or the Mac didn't say.
    public var allowedDuration: QuestionOffer? {
        allowed.flatMap { allowed in durations.first { $0.id == allowed.duration } }
    }

    private var allowed: QuestionAnswer? { closing?.reason == .allowed ? closing?.decision : nil }

    public var access: Access? {
        switch subject {
        case .useMachine(let access), .createMachines(let access): access
        default: nil
        }
    }

    // Of a file, one copy alone is offered beside the durations.
    public var offersOnce: Bool {
        if case .copyFile = subject { true } else { durations.isEmpty }
    }

    public func needsConfirmation(_ answer: QuestionAnswer) -> Bool { answer.isAllowed && answer != quickAllow }
}

// Signed and sealed once, and the same by every way it takes.
public struct SentAnswer: Hashable, Sendable, Codable {
    public var id: String
    public var question: QuestionReference
    public var answer: QuestionAnswer
    // Signed with the key that asks for the person.
    public var isConfirmed: Bool
    public var sealed: String
    // When its question ends.
    public var expiresAt: Date

    public init(
        id: String, question: QuestionReference, answer: QuestionAnswer, isConfirmed: Bool, sealed: String,
        expiresAt: Date
    ) {
        self.id = id
        self.question = question
        self.answer = answer
        self.isConfirmed = isConfirmed
        self.sealed = sealed
        self.expiresAt = expiresAt
    }
}

public enum AnswerFailure: Error, Hashable, Sendable {
    // No way to the Mac took it. The question is still open.
    case notSent(MacFailure)
    // The Mac no longer has it, or has other words for it now.
    case gone
    // The Mac or this device's keys said no.
    case refused(MacFailure)
}

public enum NotificationPermission: Hashable, Sendable { case notAsked, denied, allowed }

// Whether this device's iCloud can carry questions.
public enum CloudState: Hashable, Sendable {
    // With SHA-256, in base64url, of the account's name for this app.
    case ready(account: String)
    case noAccount
    case restricted
    // Nothing is known of the account.
    case unavailable
    // This build has no iCloud container.
    case notInThisBuild
}

// Whether iCloud notifies this device, as far as it said.
public enum CloudSubscription: Hashable, Sendable {
    case unknown, off
    case on(account: String)
    // It refused or didn't answer.
    case notTurnedOn, notTurnedOff

    public var isOn: Bool { if case .on = self { true } else { false } }
}

// What this device keeps about questions.
public struct KeptQuestions: Hashable, Sendable, Codable {
    // Those the Mac hasn't confirmed yet.
    public var answers: [SentAnswer] = []
    // The person turned notifications on.
    public var wantsNotifications = false
    // The iCloud account each Mac said it shares with this device, by the Mac's ID.
    public var sharedAccounts: [String: String] = [:]
    // The accounts in which iCloud may notify this device. More than one after a change of account.
    public var subscribedAccounts: Set<String> = []

    public init(
        answers: [SentAnswer] = [], wantsNotifications: Bool = false, sharedAccounts: [String: String] = [:],
        subscribedAccounts: Set<String> = []
    ) {
        self.answers = answers
        self.wantsNotifications = wantsNotifications
        self.sharedAccounts = sharedAccounts
        self.subscribedAccounts = subscribedAccounts
    }
}

// What a Mac answered about pushing questions to this device.
public struct MacNotifications: Hashable, Sendable {
    public var isOn: Bool
    public var problem: MacProblem?

    public init(isOn: Bool, problem: MacProblem? = nil) {
        self.isOn = isOn
        self.problem = problem
    }
}
