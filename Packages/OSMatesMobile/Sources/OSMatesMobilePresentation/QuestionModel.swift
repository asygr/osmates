import OSMatesMobileDomain
import Observation

// One question's page: how long an Allow lasts.
@Observable
public final class QuestionModel {
    public let question: AgentQuestion
    public var duration: AllowDuration
    private let questions: QuestionsModel

    public init(_ question: AgentQuestion, in questions: QuestionsModel) {
        self.question = question
        self.questions = questions
        duration = question.durations.first ?? .once
    }

    public var status: QuestionsModel.Status {
        questions.status(of: questions.question(question.reference) ?? question)
    }
    public var failure: AnswerFailure? { questions.failure(of: question) }

    public var needsConfirmation: Bool { question.needsConfirmation(.allow(duration)) }

    public func answer(_ answer: QuestionAnswer, reason: String) async -> Bool {
        await questions.answer(answer, to: question, reason: reason)
    }
}
