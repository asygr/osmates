import OSMatesMobileDomain
import OSMatesMobilePresentation
import SwiftUI

struct NotificationSettingsView: View {
    @Environment(AppModel.self) private var app
    @State private var isOn = false
    @State private var isChanging = false

    private var questions: QuestionsModel { app.own.questions }

    var body: some View {
        Form {
            switch questions.notifications {
            case nil: ProgressView().frame(maxWidth: .infinity)
            case .on, .off: choice
            case .notTurnedOn:
                choice
                NotificationProblem(text: "iCloud didn’t turn notifications on. Turn them on again.")
            case .notTurnedOff:
                choice
                NotificationProblem(
                    text: "iCloud didn’t turn notifications off, so some may still arrive. OSMates tries again.")
            case .denied:
                NotificationProblem(
                    text: "Notifications from OSMates are turned off in Settings.",
                    settings: UIApplication.openNotificationSettingsURLString)
            case .noAccount:
                NotificationProblem(
                    text:
                        "Sign in to iCloud on this \(Device.name) with the Apple Account of your Mac. Your Mac sends questions through your iCloud."
                )
            case .restricted:
                NotificationProblem(
                    text: "iCloud is restricted on this \(Device.name), so your Mac can’t send it notifications.")
            case .unavailable:
                NotificationProblem(text: "iCloud can’t be reached now. Try again later.")
            case .notInThisBuild:
                NotificationProblem(
                    text:
                        "This build of OSMates has no notifications. Questions still come up here while the app is open."
                )
            }
        }
        .navigationTitle("Notifications")
        .navigationBarTitleDisplayMode(.inline)
        .task { await questions.refresh() }
        .onChange(of: questions.notifications, initial: true) { isOn = questions.notifications == .on }
    }

    @ViewBuilder private var choice: some View {
        Section {
            Toggle("When an Agent Asks", isOn: $isOn)
                .disabled(isChanging)
                .onChange(of: isOn) { change() }
        } footer: {
            Text(
                "Your Mac sends each question through your iCloud. Only this \(Device.name) can read it. Your Mac and this \(Device.name) need the same Apple Account."
            )
        }
        ForEach(questions.notificationIssues, id: \.mac.id) { mac, issue in
            Section {
                Label {
                    Text(verbatim: issue.text)
                } icon: {
                    Image(systemName: "exclamationmark.triangle")
                }
            } header: {
                Text(verbatim: mac.name)
            }
        }
    }

    private func change() {
        guard isOn != (questions.notifications == .on), !isChanging else { return }
        isChanging = true
        Task {
            await questions.setNotifications(isOn)
            isChanging = false
            // The person may have said no to the system.
            isOn = questions.notifications == .on
        }
    }
}

extension QuestionsModel.MacIssue {
    fileprivate var text: String {
        switch self {
        case .problem(let problem): problem.text
        case .notTold: String(localized: "This Mac sends notifications once OSMates has connected to it.")
        case .off: String(localized: "This Mac doesn’t send notifications now.")
        }
    }
}

private struct NotificationProblem: View {
    let text: LocalizedStringKey
    var settings: String?
    @Environment(\.openURL) private var openURL

    var body: some View {
        Section {
            Label(text, systemImage: "bell.slash")
            if let settings, let url = URL(string: settings) {
                Button("Open Settings") { openURL(url) }
            }
        }
    }
}
