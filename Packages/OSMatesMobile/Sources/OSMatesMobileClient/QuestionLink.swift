import OSMatesMobileDomain
import OSMatesMobileQuestions
import OSMatesRemoteAPI
import OSMatesRemoteProtocol
import OpenAPIRuntime

extension RemoteMacLink {
    public func questions() async throws(MacFailure) -> [AgentQuestion] {
        var questions: [AgentQuestion] = []
        var cursor: String?
        for _ in 0..<Self.mostPages {
            let page = try await call { [cursor] in
                try await client.listQuestions(query: .init(limit: Self.pageLimit, cursor: cursor)).ok.body.json
            }
            questions += page.items.compactMap(question)
            cursor = page.nextCursor
            if cursor == nil { break }
        }
        return questions
    }

    // Nil for one the Mac didn't sign for this device: it isn't shown, and couldn't be answered.
    private func question(_ entry: Components.Schemas.QuestionEntry) -> AgentQuestion? {
        guard let token = entry.token, let opened = try? reader.question(token: token) else { return nil }
        return AgentQuestion(opened, closing: entry.closing)
    }

    public func send(_ answer: SentAnswer) async throws(MacFailure) -> AgentQuestion {
        let id = answer.question.questionID
        let entry: Components.Schemas.QuestionEntry
        do throws(MacFailure) {
            entry = try await call {
                let body = Components.RequestBodies.Answer.applicationJose(HTTPBody(answer.sealed))
                if answer.isConfirmed {
                    return try await client.confirmAnswer(path: .init(questionId: id), body: body).ok.body.json
                }
                return try await client.answerQuestion(path: .init(questionId: id), body: body).ok.body.json
            }
        } catch {
            // Somebody or the Mac's clock was first. The question says who.
            guard error.isRefusal(MacProblem.questionClosed) || error.isRefusal(MacProblem.questionExpired) else {
                throw error
            }
            entry = try await call { try await client.getQuestion(path: .init(questionId: id)).ok.body.json }
        }
        guard let question = question(entry) else {
            throw .refused(MacProblem(code: MacProblem.questionChanged, title: ""))
        }
        return question
    }

    public func setNotifications(_ isOn: Bool, account: String?) async throws(MacFailure) -> MacNotifications {
        let answer = try await call {
            try await client.setNotifications(body: .json(.init(questions: isOn, cloudAccount: account))).ok.body.json
        }
        return MacNotifications(isOn: answer.questions, problem: answer.problem.map(MacProblem.init))
    }
}
