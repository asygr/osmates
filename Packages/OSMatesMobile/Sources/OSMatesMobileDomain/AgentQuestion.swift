import Foundation

public struct QuestionReference: Hashable, Sendable, Codable {
    public var macID: String
    public var questionID: String

    public init(macID: String, questionID: String) {
        self.macID = macID
        self.questionID = questionID
    }
}

// How long an Allow lasts, by the names the Mac has for it.
public enum AllowDuration: String, Hashable, Sendable, Codable, CaseIterable {
    // For what is asked now.
    case once
    // Until the agent's session ends.
    case session
    case day = "24h"
    case always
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

public enum QuestionAnswer: Hashable, Sendable, Codable {
    case deny
    case allow(AllowDuration)

    public var isAllowed: Bool { self != .deny }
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
        case newMachines
        // With the Mac's folders it reaches.
        case machine([SharedFolder])
        case folder(MacItem)
        case file(MacItem)
        case forward([Forward])
        // The reason is the agent's words.
        case destination(rule: String, reason: String)
        case usb(USBDevice)
        case deleteMachine(snapshotCount: Int)
        // One of a later Mac: the Mac's words are all there is.
        case other
    }

    public struct MacItem: Hashable, Sendable {
        public var path: String
        // Written to, not read.
        public var isInto: Bool

        public init(path: String, isInto: Bool) {
            self.path = path
            self.isInto = isInto
        }

        public var name: String {
            let name = (path as NSString).lastPathComponent
            return name.isEmpty ? path : name
        }
    }

    public struct USBDevice: Hashable, Sendable {
        public var name: String
        public var vendorID: Int
        public var productID: Int
        public var serial: String?

        public init(name: String, vendorID: Int, productID: Int, serial: String? = nil) {
            self.name = name
            self.vendorID = vendorID
            self.productID = productID
            self.serial = serial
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

    public var id: String
    public var macID: String
    // The Mac's words, in English, for a question this version doesn't know.
    public var title: String
    public var summary: String
    public var asker: Asker
    public var machineID: String?
    public var machineName: String?
    public var subject: Subject
    // The one to preselect first.
    public var durations: [AllowDuration]
    // False for a question this version can't show in full. It can still be refused here.
    public var canBeAllowedHere: Bool
    // How long the one Allow lasts that needs no proof of the person.
    public var quickAllow: AllowDuration?
    public var askedAt: Date
    public var expiresAt: Date
    // As the Mac signed it for this device. An answer names it.
    public var token: String
    public var closing: QuestionClosing?

    public init(
        id: String, macID: String, title: String, summary: String, asker: Asker, machineID: String? = nil,
        machineName: String? = nil, subject: Subject, durations: [AllowDuration] = [.once],
        canBeAllowedHere: Bool = true,
        quickAllow: AllowDuration? = nil, askedAt: Date, expiresAt: Date, token: String = "",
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

    // How long the Allow is for that somebody gave.
    public var allowedDuration: AllowDuration? {
        guard closing?.reason == .allowed, case .allow(let duration) = closing?.decision else { return nil }
        return duration
    }

    public var isDeletion: Bool { if case .deleteMachine = subject { true } else { false } }

    public func needsConfirmation(_ answer: QuestionAnswer) -> Bool {
        guard case .allow(let duration) = answer else { return false }
        return duration != quickAllow
    }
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
