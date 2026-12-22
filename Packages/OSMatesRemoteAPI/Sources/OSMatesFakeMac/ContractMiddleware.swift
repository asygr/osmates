import CryptoKit
import Foundation
import HTTPTypes
import OSMatesRemoteAPI
import OSMatesRemoteProtocol
import OpenAPIRuntime
import Synchronization

// The rules every operation follows, once, before any handler runs. An operation without a rule is refused.
final class ContractMiddleware: ServerMiddleware {
    typealias Next =
        @Sendable (HTTPRequest, HTTPBody?, ServerRequestMetadata) async throws -> (HTTPResponse, HTTPBody?)

    private struct Answer {
        var response: HTTPResponse
        var body: Data
    }

    private struct Key: Hashable {
        var caller: String
        var key: String
    }

    private struct Attempt {
        var number: Int
        var fingerprint: Data
        var start: Date
        // Nil while it is under way.
        var answer: Answer?
    }

    private struct State {
        var attempts: [Key: Attempt] = [:]
        var count = 0
    }

    static let keyLifetime: TimeInterval = 24 * 60 * 60
    static let keysPerCaller = 1000

    private static let answers: Set = [Operations.AnswerQuestion.id, Operations.ConfirmAnswer.id]
    private static let pairing: Set = [Operations.StartPairing.id, Operations.RevealPairingNonce.id]
    private static let longestAnswer = 1 << 20

    private let macID: String
    private let rules: [String: OperationRule]
    private let passkeys: Confirmations
    private let nonces: Confirmations
    private let requestKey = SymmetricKey(size: .bits256)
    private let now: @Sendable () -> Date
    private let state = Mutex(State())

    init(
        macID: String, passkeys: Confirmations, rules: [String: OperationRule], now: @escaping @Sendable () -> Date
    ) {
        self.macID = macID
        self.passkeys = passkeys
        self.rules = rules
        self.now = now
        nonces = Confirmations(limit: 16, isLimitPerCaller: true, now: now)
    }

    func intercept(
        _ request: HTTPRequest, body: HTTPBody?, metadata: ServerRequestMetadata, operationID: String, next: Next
    ) async throws -> (HTTPResponse, HTTPBody?) {
        do {
            return try await answer(request, body, metadata, operationID, next)
        } catch let error as ProblemError {
            return try error.response()
        } catch let error as ServerError {
            return try Self.problem(of: error).response()
        }
    }

    // The runtime's own ErrorHandlingMiddleware answers without a body, which this contract doesn't allow.
    private static func problem(of error: ServerError) -> ProblemError {
        switch error.underlyingError {
        case let problem as ProblemError: problem
        case let missing as Unimplemented:
            ProblemError(501, .noSuchOperation, "\(missing.operation) isn't there yet.")
        case let known as any HTTPResponseConvertible where known.httpStatus.code < 500:
            ProblemError(400, .invalidRequest, "The request can't be read.")
        case is DecodingError: ProblemError(400, .invalidRequest, "The request can't be read.")
        default: ProblemError(500, .internalError, "Something went wrong on this Mac.")
        }
    }

    private func answer(
        _ request: HTTPRequest, _ body: HTTPBody?, _ metadata: ServerRequestMetadata, _ operationID: String,
        _ next: Next
    ) async throws -> (HTTPResponse, HTTPBody?) {
        guard let rule = rules[operationID] else {
            throw ProblemError(500, .internalError, "\(operationID) has no rule.")
        }
        let type = String((request.headerFields[.contentType] ?? "").prefix { $0 != ";" }).lowercased()
        // An upload's body is streamed, so its key stands for the file and only the target is compared.
        let isStreamed = type == "application/octet-stream"
        func collected() async throws -> Data? {
            guard let body, !isStreamed else { return nil }
            return try await Self.collect(body, upTo: Self.longestBody(of: type, operationID))
        }

        guard let caller = Caller.current, caller.kind != .anyone else {
            guard rule.allows(.anyone) else {
                throw ProblemError(401, .deviceNotPaired, "This Mac isn't paired with the device.")
            }
            return try await next(request, collected().map { HTTPBody($0) } ?? body, metadata)
        }
        guard rule.allows(caller.kind) else {
            throw ProblemError(404, .callerNotAllowed, "This device can't do that.")
        }
        // A device's answer to a question carries its proof in the token, so only a token may go on without another.
        let isToken = type == "application/jose"
        if Self.answers.contains(operationID), isToken != (caller.kind != .browser) {
            throw ProblemError(400, .badToken, "The answer can't be read.")
        }

        let bytes = try await collected()
        var code = HMAC<SHA256>(key: requestKey)
        code.update(data: Data("\(request.method.rawValue) \(request.path ?? "")\n".utf8))
        code.update(data: bytes ?? Data())
        let fingerprint = Data(code.finalize())

        let key = try rule.needsKey(request.method) ? Self.key(of: request, by: caller) : nil
        // Before the confirmation: the person isn't asked again for an answer that got lost.
        if let key, let kept = try kept(key, fingerprint) { return (kept.response, HTTPBody(kept.body)) }
        if rule.risk == .confirm, !(operationID == Operations.ConfirmAnswer.id && isToken) {
            if caller.kind == .browser {
                try confirmWithPasskey(caller, fingerprint)
            } else {
                try confirm(request, bytes, caller, fingerprint)
            }
        }
        return try await run(key, fingerprint) { try await next(request, bytes.map { HTTPBody($0) } ?? body, metadata) }
    }

    private static func longestBody(of type: String, _ operationID: String) -> Int {
        if type == "text/plain" { return 16 << 20 }
        return pairing.contains(operationID) ? 16 * 1024 : 64 * 1024
    }

    private static func collect(_ body: HTTPBody, upTo limit: Int) async throws -> Data {
        var data = Data()
        for try await chunk in body {
            guard data.count + chunk.count <= limit else {
                throw ProblemError(413, .tooLarge, "This is more than the Mac takes at once.")
            }
            data += chunk
        }
        return data
    }

    // MARK: - Idempotency-Key

    private static func key(of request: HTTPRequest, by caller: Caller) throws -> Key {
        guard let text = request.headerFields[.idempotencyKey] else {
            throw ProblemError(400, .idempotencyKeyMissing, "The request has no Idempotency-Key.")
        }
        guard text.wholeMatch(of: /"[A-Za-z0-9-]{16,64}"/) != nil else {
            throw ProblemError(400, .invalidRequest, "The Idempotency-Key isn't a quoted UUID.")
        }
        return Key(caller: caller.id, key: text)
    }

    private func kept(_ key: Key, _ fingerprint: Data) throws -> Answer? {
        let now = now()
        let attempt = state.withLock { state in
            state.attempts = state.attempts.filter { $0.value.answer == nil || now < $0.value.start + Self.keyLifetime }
            return state.attempts[key]
        }
        guard let attempt else { return nil }
        guard attempt.fingerprint == fingerprint else {
            throw ProblemError(422, .idempotencyKeyReused, "This Idempotency-Key was for another request.")
        }
        guard let answer = attempt.answer else {
            throw ProblemError(409, .idempotencyKeyInUse, "This request is still under way.")
        }
        return answer
    }

    private func run(
        _ key: Key?, _ fingerprint: Data, _ work: () async throws -> (HTTPResponse, HTTPBody?)
    ) async throws -> (HTTPResponse, HTTPBody?) {
        guard let key else { return try await work() }
        let now = now()
        let isFirst = state.withLock { state in
            guard state.attempts[key] == nil else { return false }
            let own = state.attempts.filter { $0.key.caller == key.caller }
            if own.count >= Self.keysPerCaller,
                let oldest = own.filter({ $0.value.answer != nil }).min(by: { $0.value.number < $1.value.number })
            {
                state.attempts[oldest.key] = nil
            }
            state.count += 1
            state.attempts[key] = Attempt(number: state.count, fingerprint: fingerprint, start: now)
            return true
        }
        guard isFirst else { throw ProblemError(409, .idempotencyKeyInUse, "This request is still under way.") }
        do {
            let (response, answer) = try await work()
            let body = if let answer { try await Data(collecting: answer, upTo: Self.longestAnswer) } else { Data() }
            state.withLock { $0.attempts[key]?.answer = Answer(response: response, body: body) }
            return (response, HTTPBody(body))
        } catch {
            state.withLock { $0.attempts[key] = nil }
            throw error
        }
    }

    // MARK: - Confirming

    private func confirmWithPasskey(_ caller: Caller, _ fingerprint: Data) throws {
        if passkeys.takeConfirmed(by: caller, for: fingerprint) { return }
        var problem = ProblemError(401, .confirmationRequired, "Confirm that it's you.")
        problem.confirmation = .init(
            ticket: passkeys.ask(caller, about: fingerprint),
            publicKey: .init(additionalProperties: try .init(unvalidatedValue: ["userVerification": "required"])))
        throw problem
    }

    private func confirm(_ request: HTTPRequest, _ body: Data?, _ caller: Caller, _ fingerprint: Data) throws {
        guard let key = caller.confirmationKey else {
            throw ProblemError(409, .confirmationInvalid, "This device has no passcode to confirm with.")
        }
        if let nonce = try? ConfirmationSignature.nonce(of: request),
            nonces.take(nonce, by: caller, for: fingerprint),
            (try? ConfirmationSignature.verify(request, body: body, nonce: nonce, macID: macID, key: key)) != nil
        {
            return
        }
        let challenge = try ConfirmationSignature.challenge(
            for: request, hasBody: body != nil, keyID: key.thumbprint, nonce: nonces.ask(caller, about: fingerprint),
            macID: macID)
        throw ProblemError(
            401, .confirmationRequired, "Confirm that it's you.", fields: [(.acceptSignature, challenge)])
    }
}

extension OperationRule {
    func needsKey(_ method: HTTPRequest.Method) -> Bool { !isRepeatSafe && (risk == .confirm || method == .post) }
}
