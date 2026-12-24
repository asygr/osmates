import OSMatesMobileDomain
import OSMatesMobilePresentation
import SwiftUI

// One question: what an Allow gives, and the answers to it. In the Questions tab, or in a sheet over a machine's screen.
struct QuestionPage: View {
    let reference: QuestionReference
    @Environment(AppModel.self) private var app

    var body: some View {
        Group {
            if let question = app.library.questions.question(reference) {
                // An earlier answer or the clock changes the question, never what an Allow of it gives.
                QuestionBody(question, in: app).id(question.token)
            } else if app.library.phase == .loading {
                ProgressView()
            } else {
                ContentUnavailableView(
                    "Question Not Found", systemImage: "questionmark.square.dashed",
                    description: Text("It isn’t on your Mac anymore."))
            }
        }
        .navigationTitle("Question")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct QuestionBody: View {
    @State private var model: QuestionModel
    @State private var actions: ActionModel
    @Environment(AppModel.self) private var app
    @Environment(\.dynamicTypeSize) private var typeSize

    private static let failureID = "failure"

    init(_ question: AgentQuestion, in app: AppModel) {
        _model = State(initialValue: QuestionModel(question, in: app.library.questions))
        _actions = State(initialValue: ActionModel(app))
    }

    private var question: AgentQuestion { model.question }
    // With how it ended.
    private var shown: AgentQuestion { app.library.questions.question(question.reference) ?? question }
    private var macName: String { app.library.questions.macName(of: question) }

    var body: some View {
        ScrollViewReader { scroll in
            page
                .onChange(of: model.shownFailure) {
                    guard let failure = model.shownFailure else { return }
                    AccessibilityNotification.Announcement(failure.text(mac: macName)).post()
                    if typeSize.isAccessibilitySize { scroll.scrollTo(Self.failureID, anchor: .top) }
                }
        }
    }

    @ViewBuilder private var page: some View {
        let status = model.status
        Form {
            if let failure = model.shownFailure, typeSize.isAccessibilitySize {
                Section { AnswerFailureLabel(failure: failure, macName: macName).id(Self.failureID) }
            }
            if status != .waiting {
                Section {
                    StatusRow(status: status, macName: macName)
                    if let duration = shown.allowedDuration {
                        LabeledContent("Allowed For") { Text(verbatim: duration.title) }
                    }
                }
            }
            Section {
                VStack(alignment: .leading) {
                    Text(verbatim: question.title)
                        .font(.title2.bold())
                        .accessibilityAddTraits(.isHeader)
                    Text(verbatim: question.summary)
                }
            }
            if status == .waiting, !question.canBeAllowedHere {
                Section {
                    Label(
                        "This app can’t show everything this question gives. To allow it, answer on your Mac or update OSMates on this \(Device.name).",
                        systemImage: "arrow.down.circle")
                }
            }
            QuestionSubjectSections(question: shown, added: $model.added, isWaiting: status == .waiting)
            if status == .waiting, question.canBeAllowedHere, !question.durations.isEmpty {
                DurationSection(question: question, duration: $model.duration)
            }
            Section("Who Asks") {
                AskerRows(
                    question: question, macName: macName,
                    timeLeft: status == .waiting ? app.library.questions.timeLeft(of: question) : nil)
            }
        }
        .safeAreaBar(edge: .bottom) {
            if isAnswerable(status) { AnswerBar(model: model, macName: macName) { answer($0) } }
        }
        // The page's text would run through the buttons' glass.
        .scrollEdgeEffectStyle(.hard, for: .bottom)
        .orders(actions)
        .sensoryFeedback(trigger: status) { _, new in
            if case .ended = new { .success } else { nil }
        }
        .onChange(of: status) {
            guard status != .waiting else { return }
            AccessibilityNotification.Announcement(status.shortText).post()
        }
        #if DEBUG
            .task {
                guard let answer = StagedScene.current?.answer(to: question) else { return }
                self.answer(answer)
            }
        #endif
    }

    private func isAnswerable(_ status: QuestionsModel.Status) -> Bool {
        switch status {
        case .waiting, .sending: true
        default: false
        }
    }

    private func answer(_ answer: QuestionAnswer) {
        Task {
            guard await !model.answer(answer, reason: question.title) else { return }
            if model.failure == .refused(.cannotConfirm) { actions.needsHelp(with: question.macID) }
        }
    }
}

private struct StatusRow: View {
    let status: QuestionsModel.Status
    let macName: String

    var body: some View {
        Label {
            VStack(alignment: .leading) {
                Text(verbatim: status.shortText)
                if let detail = status.detail(mac: macName) {
                    Text(verbatim: detail)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
        } icon: {
            Image(systemName: status.symbol)
        }
        .accessibilityElement(children: .combine)
    }
}

private struct AskerRows: View {
    let question: AgentQuestion
    let macName: String
    let timeLeft: ClosedRange<Date>?

    var body: some View {
        LabeledContent("Agent") {
            VStack(alignment: .trailing) {
                Text(verbatim: question.asker.name)
                if let identity = question.asker.identityText {
                    Text(verbatim: identity).font(.footnote)
                }
            }
            .multilineTextAlignment(.trailing)
        }
        if let name = question.asker.reportedName {
            LabeledContent("Calls Itself") { Text(verbatim: name) }
        }
        if let device = question.asker.device {
            LabeledContent("Runs On") { Text(verbatim: device) }
        }
        LabeledContent("Mac") { Text(verbatim: macName) }
        if let machine = question.machineName {
            LabeledContent("Machine") { Text(verbatim: machine) }
        }
        LabeledContent("Asked At") { Text(verbatim: question.askedAt.shortMoment) }
        if let timeLeft {
            LabeledContent("Time Left") { Text(timerInterval: timeLeft).monospacedDigit() }
        }
    }
}

private struct DurationSection: View {
    let question: AgentQuestion
    @Binding var duration: String?

    var body: some View {
        Section {
            Picker("Allow For", selection: $duration) {
                if question.offersOnce { Text("This one copy").tag(String?.none) }
                ForEach(question.durations) { Text(verbatim: $0.title).tag(String?.some($0.id)) }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        } header: {
            Text("Allow For")
        } footer: {
            if case .copyFile(let copy) = question.subject, let folder = copy.folder, duration != nil {
                Text("The agent can also copy other files of “\(folder)” without asking.")
            }
        }
    }
}
