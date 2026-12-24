import HTTPTypes
import OSMatesRemoteAPI

extension OperationRule {
    // Whether a request takes an Idempotency-Key (docs/remote-protocol.md section 7).
    public func needsKey(_ method: HTTPRequest.Method) -> Bool {
        !isRepeatSafe && (risk == .confirm || method == .post)
    }
}

public enum IdempotencyKey {
    // As it was sent, with its quotes.
    public static func text(of request: HTTPRequest) throws -> String {
        guard let text = request.headerFields[.idempotencyKey] else {
            throw ProblemError(400, .idempotencyKeyMissing, "The request has no Idempotency-Key.")
        }
        guard text.wholeMatch(of: /"[A-Za-z0-9-]{16,64}"/) != nil else {
            throw ProblemError(400, .invalidRequest, "The Idempotency-Key isn't a quoted UUID.")
        }
        return text
    }
}

// A device's answer to a question carries its proof in a signed token, so only a token goes on without a confirmation,
// and a browser, which has no key to sign one with, sends none.
public enum AnswerToken {
    private static let answers: Set = [Operations.AnswerQuestion.id, Operations.ConfirmAnswer.id]

    public static func isToken(
        _ contentType: String?, for operationID: String, by caller: OperationRule.Caller
    ) throws -> Bool {
        guard answers.contains(operationID) else { return false }
        let isToken = (contentType ?? "").prefix { $0 != ";" }.lowercased() == "application/jose"
        guard isToken == (caller != .browser) else {
            throw ProblemError(400, .badToken, "The answer can't be read.")
        }
        return isToken
    }
}
