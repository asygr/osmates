import OSMatesDomain
import OSMatesPresentation
import SwiftUI

// Nothing takes Return, so a habit never allows.
public struct AgentQuestionView: View {
    private let waiting: WaitingQuestion
    private let questions: AgentQuestions

    public init(_ waiting: WaitingQuestion, questions: AgentQuestions) {
        self.waiting = waiting
        self.questions = questions
    }

    public var body: some View {
        // The next question starts with its own length and no failure.
        QuestionContent(waiting: waiting, questions: questions)
            .id(waiting.id)
    }
}

private struct QuestionContent: View {
    let waiting: WaitingQuestion
    let questions: AgentQuestions
    @State private var duration: GrantDuration
    @State private var isAnswering = false
    @State private var failure: Explanation?

    init(waiting: WaitingQuestion, questions: AgentQuestions) {
        self.waiting = waiting
        self.questions = questions
        _duration = State(initialValue: waiting.question.durations.first ?? .once)
    }

    private var question: ApprovalRequest { waiting.question }
    private var isOnce: Bool { question.durations == [.once] }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .top, spacing: 16) {
                ClientIcon(executable: question.client.executable, size: ClientIcon.inHeading)
                VStack(alignment: .leading, spacing: 6) {
                    Text(verbatim: question.title(in: .app))
                        .font(.title3.bold())
                        .accessibilityAddTraits(.isHeader)
                        .accessibilityIdentifier("question.title")
                    if let mac = waiting.macName {
                        Text(verbatim: AgentWords.onMac(mac))
                            .accessibilityIdentifier("question.mac")
                    }
                    Text(verbatim: question.detail(in: .app))
                        .textSelection(.enabled)
                        .accessibilityIdentifier("question.detail")
                    if let failure = failure ?? questions.failures[waiting.id] {
                        ExplanationView(failure)
                            .accessibilityIdentifier("question.failure")
                    }
                    if questions.others > 0 {
                        Text(verbatim: AgentWords.moreWaiting(questions.others))
                            .foregroundStyle(.secondary)
                            .accessibilityIdentifier("question.waiting")
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                length
                Spacer()
                Button(question.isDeletion ? AgentWords.keep : AgentWords.dontAllow, role: .cancel) { send(.deny) }
                    .keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("question.deny")
                Button(role: question.isDeletion ? .destructive : nil) {
                    send(.allow(duration))
                } label: {
                    if question.isDeletion {
                        Text(verbatim: AgentWords.delete).foregroundStyle(.red)
                    } else {
                        Text(verbatim: isOnce ? AgentWords.allowOnce : AgentWords.allow)
                    }
                }
                .accessibilityIdentifier("question.allow")
            }
            .controlSize(.large)
            .disabled(isAnswering || !questions.isAnswerable(waiting))
        }
        .scenePadding([.horizontal, .bottom])
        .frame(width: SheetWidth.narrow)
        .task(id: waiting) { await questions.appeared(waiting) }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("question.window")
    }

    @ViewBuilder private var length: some View {
        if question.durations.count > 1 {
            Picker(selection: $duration) {
                ForEach(question.durations, id: \.self) { duration in
                    Text(verbatim: duration.title(in: .app)).tag(duration)
                }
            } label: {
                Text("Duration", bundle: .module)
            }
            .labelsHidden()
            .fixedSize()
            .accessibilityIdentifier("question.duration")
        } else if !isOnce {
            Text(verbatim: duration.title(in: .app))
                .accessibilityIdentifier("question.duration")
        }
    }

    private func send(_ answer: ApprovalAnswer) {
        isAnswering = true
        failure = nil
        Task {
            do {
                try await questions.answer(waiting.id, with: answer)
            } catch {
                failure = Explanation(error)
            }
            isAnswering = false
        }
    }
}
