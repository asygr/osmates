import Foundation
import OSMatesMobileApplication
import OSMatesMobileDomain
import UserNotifications

// The app's words in its notifications.
public struct NoticeWords: Sendable {
    public var allow: String
    public var deny: String
    // In place of the words when the person hides previews.
    public var hidden: String
    // Of an answer from a notification that didn't count, with the Mac's name.
    public var lost: @Sendable (_ failure: LostAnswer, _ mac: String) -> String

    public init(
        allow: String, deny: String, hidden: String, lost: @escaping @Sendable (LostAnswer, String) -> String
    ) {
        self.allow = allow
        self.deny = deny
        self.hidden = hidden
        self.lost = lost
    }
}

public struct SystemNotices: QuestionNotices {
    private let words: NoticeWords
    private var center: UNUserNotificationCenter { .current() }

    public init(words: NoticeWords) { self.words = words }

    // Don't Allow is first and not destructive: a Double Tap on Apple Watch runs the first nondestructive action.
    public func register() {
        let deny = UNNotificationAction(identifier: QuestionAction.deny.rawValue, title: words.deny)
        let allow = UNNotificationAction(
            identifier: QuestionAction.allow.rawValue, title: words.allow, options: .authenticationRequired)
        center.setNotificationCategories(
            Set(
                QuestionCategory.allCases.map { category in
                    let actions =
                        switch category {
                        case .quick: [deny, allow]
                        case .careful: [deny]
                        case .unread, .closed: [UNNotificationAction]()
                        }
                    #if os(watchOS)
                        return UNNotificationCategory(
                            identifier: category.rawValue, actions: actions, intentIdentifiers: [])
                    #else
                        return UNNotificationCategory(
                            identifier: category.rawValue, actions: actions, intentIdentifiers: [],
                            hiddenPreviewsBodyPlaceholder: words.hidden)
                    #endif
                }))
    }

    public func permission() async -> NotificationPermission {
        switch await center.notificationSettings().authorizationStatus {
        case .notDetermined: .notAsked
        case .denied: .denied
        default: .allowed
        }
    }

    public func ask() async -> Bool { (try? await center.requestAuthorization(options: [.alert, .sound])) ?? false }

    public func clear(_ questions: [AgentQuestion], of macID: String) async {
        await Self.remove { $0.isOutdated(by: questions, of: macID) }
    }

    public func clearNews() async { await Self.remove { !$0.isQuestion } }

    public static func remove(_ question: QuestionReference) async { await remove { $0.isAbout(question) } }

    private static func remove(_ isOver: (ShownNotification) -> Bool) async {
        let center = UNUserNotificationCenter.current()
        let shown = await center.deliveredNotifications().map(\.request)
            .map { ShownNotification(id: $0.identifier, content: $0.content) }
        center.removeDeliveredNotifications(withIdentifiers: shown.filter(isOver).map(\.id))
    }

    public func say(_ failure: LostAnswer, about question: AgentQuestion?, macName: String) async {
        let content = failure.content(about: question, words: words.lost(failure, macName))
        try? await center.add(
            UNNotificationRequest(identifier: "lost-\(question?.id ?? "")", content: content, trigger: nil))
    }
}

extension LostAnswer {
    // The question again. Its buttons come with it only when another try can work.
    func content(about question: AgentQuestion?, words: String) -> UNMutableNotificationContent {
        let content = UNMutableNotificationContent()
        if let question { QuestionNotification.question(question).fill(content) { _ in "" } }
        if self != .notSent { content.categoryIdentifier = QuestionCategory.unread.rawValue }
        content.body = words
        content.sound = .default
        return content
    }
}
