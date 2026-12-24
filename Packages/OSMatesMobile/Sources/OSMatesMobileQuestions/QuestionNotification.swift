import CloudKit
import Foundation
import OSMatesMobileDomain
import OSMatesRemoteProtocol
import UserNotifications

public enum QuestionCategory: String, CaseIterable, Sendable {
    // Before the extension opened the question.
    case unread = "question.unread"
    // Don't Allow, and the Allow that needs no proof beyond an unlocked device.
    case quick = "question.quick"
    // Don't Allow alone. An Allow is given in the app, which a tap opens.
    case careful = "question.careful"
    case deletion = "question.deletion"
    case closed = "question.closed"
}

public enum QuestionAction: String, Sendable {
    case deny = "question.deny"
    case allow = "question.allow"
}

// What a notification of the app says. A locked screen shows it.
public enum QuestionNotification: Hashable, Sendable {
    case question(AgentQuestion)
    case closed(QuestionReference, QuestionClosing)
    // Already gone from iCloud, or over.
    case over
    // For another of the person's devices, or from a Mac this one isn't paired with.
    case notMine
    case unread

    static let tokenKey = "osmates.question"
    static let macKey = "osmates.mac"
    static let idKey = "osmates.id"

    // Of the record with this name.
    public static func read(
        named name: String, records: any QuestionRecords, macs: [PairedMac], key: any SealingKey, at now: Date
    ) async -> QuestionNotification {
        do {
            guard let envelope = try await records.record(named: name)?.envelope else { return .over }
            let reader = QuestionReader(macs)
            guard QuestionRecordName.questionClosed(by: name) == nil else {
                let opened = try reader.closing(in: envelope, named: name, with: key)
                return .closed(
                    QuestionReference(macID: opened.macID, questionID: opened.questionID),
                    QuestionClosing(opened.closing))
            }
            let question = AgentQuestion(try reader.question(in: envelope, named: name, with: key))
            return question.isWaiting(at: now) ? .question(question) : .over
        } catch QuestionReadingFailure.notForThisDevice, QuestionReadingFailure.unknownMac {
            return .notMine
        } catch {
            return .unread
        }
    }

    // The record a push from iCloud is about.
    public static func recordName(in userInfo: [AnyHashable: Any]) -> String? {
        (CKNotification(fromRemoteNotificationDictionary: userInfo) as? CKQueryNotification)?.recordID?.recordName
    }

    // `words` are the app's: a question's title without a path, an address or a reason, and a line for the others.
    public func fill(_ content: UNMutableNotificationContent, words: (QuestionNotification) -> String) {
        switch self {
        case .question(let question):
            content.title = words(self)
            content.body = question.machineName ?? ""
            let category: QuestionCategory =
                question.isDeletion ? .deletion : question.quickAllow == nil ? .careful : .quick
            content.categoryIdentifier = category.rawValue
            content.interruptionLevel = .timeSensitive
            content.threadIdentifier = question.macID
            content.userInfo[Self.tokenKey] = question.token
            content.userInfo[Self.macKey] = question.macID
            content.userInfo[Self.idKey] = question.id
        // The subscription's own line stays.
        case .unread: break
        case .closed, .over, .notMine:
            content.userInfo[Self.macKey] = reference?.macID
            content.userInfo[Self.idKey] = reference?.questionID
            content.body = words(self)
            content.sound = nil
            content.interruptionLevel = .passive
            content.categoryIdentifier = QuestionCategory.closed.rawValue
            if let reference { content.threadIdentifier = reference.macID }
        }
    }

    private var reference: QuestionReference? {
        switch self {
        case .question(let question): question.reference
        case .closed(let reference, _): reference
        case .over, .notMine, .unread: nil
        }
    }

    // The signed question a notification was made of.
    public static func token(in content: UNNotificationContent) -> String? {
        content.userInfo[tokenKey] as? String
    }

    public static func reference(in content: UNNotificationContent) -> QuestionReference? {
        guard let mac = content.userInfo[macKey] as? String, let id = content.userInfo[idKey] as? String else {
            return nil
        }
        return QuestionReference(macID: mac, questionID: id)
    }
}
