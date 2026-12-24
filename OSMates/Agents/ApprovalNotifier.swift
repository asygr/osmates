import Foundation
import OSMatesDomain
import OSMatesInterface
import OSMatesPresentation
import UserNotifications
import os

// The notification of a question nobody answered in time.
@MainActor
final class ApprovalNotifier {
    static let categories: Set<UNNotificationCategory> = [
        UNNotificationCategory(
            identifier: identifier,
            actions: [
                UNNotificationAction(identifier: deny, title: AgentWords.dontAllow),
                UNNotificationAction(identifier: allow, title: AgentWords.allow, options: .authenticationRequired),
            ],
            intentIdentifiers: []),
        UNNotificationCategory(
            identifier: deletionIdentifier, actions: [UNNotificationAction(identifier: deny, title: AgentWords.keep)],
            intentIdentifiers: []),
    ]
    nonisolated static let identifier = "approval"
    nonisolated static let deletionIdentifier = "approval-deletion"
    private static let deny = "deny"
    private static let allow = "allow"

    weak var questions: AgentQuestions?
    private let authorization: NotificationAuthorization
    private let posts = NotificationPosts(retryingAfter: NotificationRequests.retry)
    private let logger = Logger(subsystem: "com.osmates.OSMates", category: "notifications")

    init(authorization: NotificationAuthorization) {
        self.authorization = authorization
    }

    func remind(_ waiting: WaitingQuestion) {
        let question = waiting.question
        let content = UNMutableNotificationContent()
        content.title = question.title(in: .app)
        content.body = AgentWords.notice(question)
        content.threadIdentifier = Self.thread(of: waiting)
        content.interruptionLevel = .active
        content.categoryIdentifier = question.isDeletion ? Self.deletionIdentifier : Self.identifier
        content.userInfo = ["approval": question.id.description]
        if let mac = waiting.mac {
            content.userInfo["mac"] = mac.description
        }
        if let name = waiting.macName {
            content.subtitle = AgentWords.onMac(name)
        }
        let request = UNNotificationRequest(identifier: question.id.description, content: content, trigger: nil)
        #if DEBUG
            NoticeLog.write(
                "post", id: request.identifier, content: request.content,
                actions: Self.categories.first { $0.identifier == request.content.categoryIdentifier }?.actions ?? [])
        #endif
        // The person is asked about notifications when they connect an agent, never over a question.
        posts.post(request.identifier) { [authorization] in
            guard await authorization.isAllowed() else { return }
            try await UNUserNotificationCenter.current().add(request)
        } refused: { [logger] identifier, error, _ in
            logger.error(
                "The notification \(identifier, privacy: .public) was not posted: \(String(describing: error), privacy: .public)"
            )
        }
    }

    private static func thread(of waiting: WaitingQuestion) -> String {
        if let mac = waiting.mac { return mac.description }
        return waiting.question.subject.machine.map { "machine-\($0)" } ?? "agents"
    }

    func withdraw(_ id: ApprovalID) {
        posts.withdraw(id.description)
        let center = UNUserNotificationCenter.current()
        center.removeDeliveredNotifications(withIdentifiers: [id.description])
        center.removePendingNotificationRequests(withIdentifiers: [id.description])
    }

    func respond(to action: String, info: [String: String]) {
        guard let questions, let question = info["approval"].flatMap(ApprovalID.init) else { return }
        let id = WaitingQuestion.ID(question, mac: info["mac"].flatMap(RemoteDeviceID.init))
        switch action {
        case Self.deny: Task { await questions.deny(id) }
        case Self.allow: Task { await questions.allow(id) }
        case UNNotificationDefaultActionIdentifier: questions.show(id)
        default: break
        }
    }
}
