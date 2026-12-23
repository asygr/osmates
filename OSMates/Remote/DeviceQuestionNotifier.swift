import AppKit
import OSMatesDomain
import OSMatesInterface
import OSMatesPlatform
import OSMatesPresentation
import UserNotifications
import os

// An iPhone or iPad that asks for this Mac: with OSMates active its link opens the window at once; otherwise a
// notification with no action shows, and a click opens the link. Only the window allows.
@MainActor
final class DeviceQuestionNotifier {
    nonisolated static let identifier = "device-question"
    static let category = UNNotificationCategory(
        identifier: identifier, actions: [], intentIdentifiers: [], options: [.hiddenPreviewsShowTitle])

    private let posts: NotificationPosts
    private let logger = Logger(subsystem: "com.osmates.OSMates", category: "notifications")

    init(authorization: NotificationAuthorization) {
        posts = NotificationPosts(retryingAfter: NotificationRequests.retry) { await authorization.ask() }
    }

    func announce(_ question: PairedDevicesModel.Question) {
        if NSApp.isActive {
            open(question.id)
            return
        }
        NSApp.requestUserAttention(.informationalRequest)
        let content = UNMutableNotificationContent()
        content.title = DeviceQuestionView.title(of: question)
        content.body = String(localized: "It asks from \(question.address). Answer it in OSMates.")
        content.threadIdentifier = Self.identifier
        content.interruptionLevel = .active
        content.categoryIdentifier = Self.identifier
        content.userInfo = ["question": question.id.uuidString]
        let request = UNNotificationRequest(identifier: name(question.id), content: content, trigger: nil)
        NotificationRequests.post(request, in: posts, logger: logger)
    }

    func withdraw(_ id: UUID) {
        posts.withdraw(name(id))
        let center = UNUserNotificationCenter.current()
        center.removeDeliveredNotifications(withIdentifiers: [name(id)])
        center.removePendingNotificationRequests(withIdentifiers: [name(id)])
    }

    func respond(info: [String: String]) {
        guard let id = info["question"].flatMap(UUID.init) else { return }
        open(id)
    }

    private func name(_ id: UUID) -> String { "\(Self.identifier)-\(id.uuidString)" }

    private func open(_ id: UUID) {
        NSApp.unhide(nil)
        AppLinkOpener.open(PairedDevicesModel.link(to: id), in: Bundle.main.bundleURL)
    }
}
