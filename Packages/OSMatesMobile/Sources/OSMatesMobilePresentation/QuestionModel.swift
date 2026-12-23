import OSMatesMobileDomain
import Observation

// One question's page: what the person chose, and what an Allow would give.
@Observable
public final class QuestionModel {
    public let question: AgentQuestion
    // Beyond what the agent asks for.
    public var added: Set<String> = []
    // Nil for this one act.
    public var duration: String?
    private let questions: QuestionsModel

    public init(_ question: AgentQuestion, in questions: QuestionsModel) {
        self.question = question
        self.questions = questions
        duration = question.offersOnce ? nil : question.durations.first?.id
    }

    public var status: QuestionsModel.Status {
        questions.status(of: questions.question(question.reference) ?? question)
    }
    public var failure: AnswerFailure? { questions.failure(of: question) }

    public var allow: QuestionAnswer {
        let needed = question.access?.needed.map(\.id) ?? []
        return QuestionAnswer(isAllowed: true, scopes: added.union(needed), duration: duration)
    }

    public var needsConfirmation: Bool { question.needsConfirmation(allow) }

    public func answer(_ answer: QuestionAnswer, reason: String) async -> Bool {
        await questions.answer(answer, to: question, reason: reason)
    }
}
