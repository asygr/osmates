import Foundation
import OSMatesMobileDevice
import OSMatesMobileDomain
import OSMatesMobileQuestions
import Synchronization
import UserNotifications
import WidgetKit

// Opens the sealed question a notification of iCloud names. It has the one key that opens, and none that answers.
final class NotificationService: UNNotificationServiceExtension {
    private let delivery = Delivery()

    override func didReceive(
        _ request: UNNotificationRequest, withContentHandler handler: @escaping (UNNotificationContent) -> Void
    ) {
        delivery.begin(request.content, handler)
        Task { [delivery] in await delivery.finish() }
    }

    override func serviceExtensionTimeWillExpire() { delivery.deliver(nil) }
}

private final class Delivery: Sendable {
    // The system takes the handler's one call on any thread.
    private struct Waiting: @unchecked Sendable {
        var content: UNNotificationContent
        var handler: (UNNotificationContent) -> Void
    }

    private let waiting = Mutex<Waiting?>(nil)

    func begin(_ content: UNNotificationContent, _ handler: @escaping (UNNotificationContent) -> Void) {
        let new = Waiting(content: content, handler: handler)
        waiting.withLock { $0 = new }
    }

    // As it came when `content` is nil: iCloud's own line says that an agent waits.
    func deliver(_ content: UNNotificationContent?) {
        let last = waiting.withLock { waiting in
            defer { waiting = nil }
            return waiting
        }
        last?.handler(content ?? last?.content ?? UNNotificationContent())
    }

    func finish() async {
        guard let old = waiting.withLock({ $0?.content }),
            let content = old.mutableCopy() as? UNMutableNotificationContent
        else { return deliver(nil) }
        let notification = await read(QuestionNotification.recordName(in: old.userInfo))
        notification.fill(content) { $0.text }
        // Before the new one is shown, so that both are never there.
        if case .closed(let question, _) = notification { await SystemNotices.remove(question) }
        await tellWidgets(notification)
        deliver(content)
    }

    private func tellWidgets(_ notification: QuestionNotification) async {
        guard BuildFeatures.current.appGroup != nil, let folder = try? BuildFeatures.current.folder() else { return }
        let file = GlanceFile(folder: folder)
        switch notification {
        case .question(let question):
            try? await file.change { glance in
                guard !glance.questions.contains(where: { $0.id == question.reference }) else { return }
                glance.questions.append(Glance.Question(question))
            }
        case .closed(let question, _):
            try? await file.change { glance in glance.questions.removeAll { $0.id == question } }
        case .over, .notMine, .unread: return
        }
        WidgetCenter.shared.reloadAllTimelines()
    }

    private func read(_ recordName: String?) async -> QuestionNotification {
        let features = BuildFeatures.current
        guard let recordName, let container = features.cloudContainer, let folder = try? features.folder(),
            let macs = try? await MacFile(folder: folder).load(),
            let key = try? SealingKeyItem(group: features.appGroup).key()
        else { return .unread }
        return await QuestionNotification.read(
            named: recordName, records: CloudKitRecords(container: container, alerts: nil), macs: macs, key: key,
            at: .now)
    }
}

extension QuestionNotification {
    // Of a question that needs no answer anymore.
    fileprivate var text: String {
        switch self {
        case .question, .unread: ""
        case .over: String(localized: "This question is over.")
        case .notMine: String(localized: "This question is for another device.")
        case .closed(_, let closing):
            switch (closing.reason, closing.by) {
            case (.allowed, .mac), (.denied, .mac): String(localized: "Answered on your Mac.")
            case (.allowed, .otherDevice), (.denied, .otherDevice): String(localized: "Answered on another device.")
            case (.allowed, .thisDevice), (.denied, .thisDevice): String(localized: "Answered on this device.")
            case (.expired, _): String(localized: "Nobody answered in time.")
            case (.withdrawn, _): String(localized: "The agent doesn’t need it anymore.")
            case (.replaced, _): String(localized: "The agent asked again.")
            case (.other, _): String(localized: "This question is over.")
            }
        }
    }
}
