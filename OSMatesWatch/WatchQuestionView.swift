import OSMatesMobileDomain
import OSMatesMobilePresentation
import SwiftUI
import WatchKit

// All of a question before its answers, which come at the end of it.
struct WatchQuestionView: View {
    let reference: QuestionReference
    @Environment(WatchAppModel.self) private var app

    var body: some View {
        if let question = app.library.questions.question(reference) {
            // An earlier answer or the clock changes the question, never what an Allow of it gives.
            WatchQuestionBody(question: question, questions: app.library.questions).id(question.token)
        } else if app.library.phase == .loading || app.library.mac(reference.macID)?.questionsAreUnread == true {
            ProgressView()
        } else {
            ContentUnavailableView(
                "Question Not Found", systemImage: "questionmark.square.dashed",
                description: Text("It isn’t on your Mac anymore."))
        }
    }
}

private struct WatchQuestionBody: View {
    let question: AgentQuestion
    let questions: QuestionsModel
    @Environment(\.isLuminanceReduced) private var isDimmed

    private var status: QuestionsModel.Status { questions.status(of: question) }
    private var macName: String { questions.macName(of: question) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                if status != .waiting {
                    Label {
                        Text(verbatim: status.shortText)
                    } icon: {
                        Image(systemName: status.symbol)
                    }
                }
                // Read as one, since the second can be a path alone.
                VStack(alignment: .leading, spacing: 10) {
                    Text(verbatim: question.titleText).font(.headline)
                    Text(verbatim: question.detailText)
                }
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(.isHeader)
                WatchPart("Agent", askerText)
                WatchPart("Mac", macName)
                if status == .waiting, let left = questions.timeLeft(of: question) {
                    // Seconds aren't drawn while the screen is dimmed.
                    if isDimmed {
                        WatchPart("Answer Until", question.expiresAt.formatted(date: .omitted, time: .shortened))
                    } else {
                        VStack(alignment: .leading) {
                            Text("Time Left").font(.footnote).foregroundStyle(.secondary)
                            Text(timerInterval: left).monospacedDigit()
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
                if let failure = questions.failure(of: question), failure != .gone {
                    Label {
                        Text(verbatim: failure.text(mac: macName))
                    } icon: {
                        Image(systemName: "exclamationmark.triangle")
                    }
                }
                WatchAnswers(question: question, status: status) { answer in give(answer) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .scenePadding(.horizontal)
        }
        // Behind Always On and on somebody else's glance there is only that something waits.
        .privacySensitive()
        .navigationTitle("Question")
        .onChange(of: status) { _, new in
            guard new != .waiting else { return }
            AccessibilityNotification.Announcement(new.shortText).post()
            if case .ended = new { WKInterfaceDevice.current().play(.success) }
        }
    }

    private var askerText: String {
        ([
            question.asker.name, question.asker.identityText,
            question.asker.reportedName.map {
                String(localized: "Calls itself “\($0)”")
            }, question.asker.device,
        ].compactMap(\.self)).joined(separator: "\n")
    }

    private func give(_ answer: QuestionAnswer) {
        Task {
            guard await !questions.answer(answer, to: question, reason: ""),
                let failure = questions.failure(of: question)
            else { return }
            WKInterfaceDevice.current().play(.failure)
            AccessibilityNotification.Announcement(failure.text(mac: macName)).post()
        }
    }
}

private struct WatchAnswers: View {
    let question: AgentQuestion
    let status: QuestionsModel.Status
    let give: (QuestionAnswer) -> Void

    var body: some View {
        switch status {
        case .waiting, .sending:
            VStack(alignment: .leading, spacing: 8) {
                // First, so that a double tap of the fingers never allows anything.
                button(question.denyText, .deny).handGestureShortcut(.primaryAction)
                if question.canBeAllowedHere, let allow = question.quickAllow {
                    button(question.allowText, .allow(allow))
                    Text("Allow lasts for this session.").font(.footnote).foregroundStyle(.secondary)
                } else {
                    Text("To allow this, answer on your iPhone or Mac.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            .disabled(status != .waiting)
        default: EmptyView()
        }
    }

    private func button(_ title: String, _ answer: QuestionAnswer) -> some View {
        Button {
            give(answer)
        } label: {
            if status == .sending(answer) {
                ProgressView().accessibilityLabel("Sending your answer…")
            } else {
                Text(verbatim: title)
            }
        }
        .buttonStyle(.bordered)
    }
}

private struct WatchPart: View {
    let label: LocalizedStringKey
    let text: String

    init(_ label: LocalizedStringKey, _ text: String) {
        self.label = label
        self.text = text
    }

    var body: some View {
        VStack(alignment: .leading) {
            Text(label).font(.footnote).foregroundStyle(.secondary)
            Text(verbatim: text)
        }
        .accessibilityElement(children: .combine)
    }
}

extension MacSnapshot {
    fileprivate var questionsAreUnread: Bool { !isCurrent && state.failure == nil }
}
