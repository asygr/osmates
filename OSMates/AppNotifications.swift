import AppKit
import OSMatesDomain
import UserNotifications

// The notification center has a single delegate and replaces its categories as a set.
@MainActor
final class AppNotifications: NSObject, UNUserNotificationCenterDelegate {
    let authorization = NotificationAuthorization()
    let approvals: ApprovalNotifier
    let diffs = WorkspaceNotifications()
    let update: UpdateNotifications
    let notices: NoticeNotifications
    let cloudClients: CloudConsentNotifier
    let devices: DeviceQuestionNotifier

    override init() {
        approvals = ApprovalNotifier(authorization: authorization)
        cloudClients = CloudConsentNotifier(authorization: authorization)
        devices = DeviceQuestionNotifier(authorization: authorization)
        update = UpdateNotifications(authorization: authorization)
        notices = NoticeNotifications(authorization: authorization, diffs: diffs)
        super.init()
        let center = UNUserNotificationCenter.current()
        center.setNotificationCategories(
            Set([
                WorkspaceNotifications.category, UpdateNotifications.category, UpdateNotifications.problemCategory,
                CloudConsentNotifier.category, DeviceQuestionNotifier.category,
            ])
            .union(ApprovalNotifier.categories)
            .union(NoticeNotifications.categories))
        center.delegate = self
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse
    ) async {
        let content = response.notification.request.content
        let category = content.categoryIdentifier
        let action = response.actionIdentifier
        let info = content.userInfo.reduce(into: [String: String]()) { info, entry in
            if let key = entry.key as? String, let value = entry.value as? String { info[key] = value }
        }
        await respond(category: category, action: action, info: info)
    }

    private func respond(category: String, action: String, info: [String: String]) {
        switch category {
        case ApprovalNotifier.identifier, ApprovalNotifier.deletionIdentifier: approvals.respond(to: action, info: info)
        case CloudConsentNotifier.identifier: cloudClients.respond(info: info)
        case DeviceQuestionNotifier.identifier: devices.respond(info: info)
        case WorkspaceNotifications.identifier: diffs.respond(info: info)
        case UpdateNotifications.identifier, UpdateNotifications.problemIdentifier: update.respond()
        // Its own task: an action may wait for the library to load.
        case _ where Notice.categories.contains(category) || category == Notice.returnPathsCategory:
            Task { await notices.respond(action: action, info: info) }
        default: break
        }
    }

    // A creation stays in the list, which the library shows.
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        let request = notification.request
        switch request.content.categoryIdentifier {
        case ApprovalNotifier.identifier, ApprovalNotifier.deletionIdentifier, WorkspaceNotifications.identifier,
            Notice.returnPathsCategory, UpdateNotifications.identifier, UpdateNotifications.problemIdentifier,
            CloudConsentNotifier.identifier, DeviceQuestionNotifier.identifier:
            return [.banner, .list]
        default:
            let id = NoticeID(rawValue: request.identifier)
            if id == .room { return [.banner, .list, .sound] }
            return id.isHang ? [.banner, .list] : [.list]
        }
    }
}
