import Foundation
import UserNotifications
import os

// One request per launch, made in context: a Windows or macOS creation the person starts, an agent they connect or the
// first notice. Not provisional: questions need banners (ADR-0110 point 12).
@MainActor
final class NotificationAuthorization {
    private var request: Task<Void, Never>?

    func ask() async {
        if let request {
            return await request.value
        }
        let request = Task { await Self.requestAuthorization() }
        self.request = request
        await request.value
    }

    // What each poll tells osmatesd: allowed, provisional or not asked yet counts as yes.
    func delivering() async -> Bool {
        switch await Self.status() {
        case .authorized, .provisional, .notDetermined: true
        default: false
        }
    }

    func isAllowed() async -> Bool {
        [.authorized, .provisional].contains(await Self.status())
    }

    // A refusal is the person's, which Settings > General words; an error is logged.
    private nonisolated static func requestAuthorization() async {
        do {
            _ = try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge])
        } catch {
            Logger(subsystem: "com.osmates.OSMates", category: "notifications").error(
                "Notifications were not authorized: \(String(describing: error), privacy: .public)")
        }
    }

    private nonisolated static func status() async -> UNAuthorizationStatus {
        await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
    }
}
