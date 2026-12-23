import OSMatesMobileDomain
import OSMatesMobilePresentation
import OSMatesMobileQuestions
import UIKit
import UserNotifications

// Notifications reach an app without a window too, so what answers them can't belong to one.
final class AppDelegate: NSObject, UIApplicationDelegate {
    let composition = Composition.make()

    private var model: AppModel? { if case .ready(let model) = composition { model } else { nil } }

    func application(
        _ application: UIApplication, didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]?
    ) -> Bool {
        UNUserNotificationCenter.current().delegate = self
        Composition.notices.register()
        return true
    }
}

extension AppDelegate: @MainActor UNUserNotificationCenterDelegate {
    // The app shows a new question itself.
    func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        guard notification.request.trigger is UNPushNotificationTrigger else { return [.banner, .sound] }
        await model?.own.questions.refresh()
        return []
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse
    ) async {
        guard let model else { return }
        let token = QuestionNotification.token(in: response.notification.request.content)
        let isAllowed: Bool
        switch QuestionAction(rawValue: response.actionIdentifier) {
        case .allow: isAllowed = true
        case .deny: isAllowed = false
        case nil: return await model.open(notification: token)
        }
        guard let token else { return }
        if UIApplication.shared.applicationState == .background { await model.startInBackground() }
        await finishing { await model.own.questions.answerFromNotification(token: token, isAllowed: isAllowed) }
    }

    // Asks the system for the time to end `work`. When that is over sooner, the work is cancelled and says so itself.
    private func finishing(_ work: @escaping () async -> Void) async {
        let work = Task { await work() }
        let time = UIApplication.shared.beginBackgroundTask(withName: "Answer") { work.cancel() }
        await work.value
        UIApplication.shared.endBackgroundTask(time)
    }
}
