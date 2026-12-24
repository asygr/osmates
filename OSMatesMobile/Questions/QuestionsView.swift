import OSMatesMobileDomain
import OSMatesMobilePresentation
import SwiftUI

// What agents ask on every Mac, those that wait first.
struct QuestionsView: View {
    @Environment(AppModel.self) private var app
    @Environment(Navigation.self) private var navigation

    private var questions: QuestionsModel { app.library.questions }
    // Their questions may be missing here.
    private var away: [MacSection] { app.library.macs.map { MacSection($0) }.filter { $0.notice != nil } }

    var body: some View {
        List {
            QuestionRows(title: "Waiting for You", list: questions.waiting)
            NotificationOffer()
            ForEach(away) { section in
                if let notice = section.notice {
                    Section {
                        MacNoticeView(notice: notice, section: section)
                    } header: {
                        Text(verbatim: section.name)
                    } footer: {
                        Text("New questions from this Mac may be missing here.")
                    }
                }
            }
            QuestionRows(title: "Earlier", list: questions.earlier)
        }
        .overlay { if isEmpty { nothing } }
        .refreshable {
            await app.library.retryAll()
            await questions.refresh()
        }
        .navigationTitle("Questions")
        .toolbar { LeaveDemoItem() }
    }

    private var isEmpty: Bool {
        questions.waiting.isEmpty && questions.earlier.isEmpty && away.isEmpty && !questions.canOfferNotifications
    }

    @ViewBuilder private var nothing: some View {
        if app.library.phase == .loading {
            ProgressView()
        } else {
            ContentUnavailableView {
                Label("No Questions", systemImage: AppTab.questions.symbol)
            } description: {
                Text("When an agent on your Mac needs your permission, it asks here.")
            } actions: {
                Group {
                    if app.library.phase == .empty {
                        Button("Add a Mac…") { navigation.adding = app.addMac() }
                    }
                }
                .pageActions()
            }
        }
    }
}

private struct QuestionRows: View {
    let title: LocalizedStringKey
    let list: [AgentQuestion]

    var body: some View {
        if !list.isEmpty {
            Section(title) {
                ForEach(list, id: \.reference) { question in
                    NavigationLink(value: Route.question(question.reference)) { QuestionRow(question: question) }
                }
            }
        }
    }
}

private struct QuestionRow: View {
    let question: AgentQuestion
    @Environment(AppModel.self) private var app

    var body: some View {
        let questions = app.library.questions
        let status = questions.status(of: question)
        VStack(alignment: .leading) {
            Text(verbatim: question.titleText)
                .font(status == .waiting ? .headline : .body)
            Group {
                Text(verbatim: questions.macName(of: question))
                if status != .waiting {
                    Text(verbatim: status.shortText)
                } else if let timeLeft = questions.timeLeft(of: question) {
                    Text("Time left: \(Text(timerInterval: timeLeft).monospacedDigit())")
                }
            }
            .font(.subheadline)
            .foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
        .accessibilityInputLabels([Text(verbatim: question.titleText)])
    }
}

// Beside the questions it is about, before the system asks once.
private struct NotificationOffer: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        let questions = app.library.questions
        if questions.canOfferNotifications {
            Section {
                Button("Turn On Notifications") { Task { await questions.setNotifications(true) } }
            } footer: {
                Text("This \(Device.name) tells you when an agent on your Mac asks for your permission.")
            }
        }
    }
}
