import CryptoKit
import Foundation
import OSMatesRemoteAPI
import OSMatesRemoteProtocol
import Synchronization

// The questions of the fake Mac: signs each for who reads it, and takes the first answer that counts.
public final class FakeQuestions: Sendable {
    public typealias Schemas = Components.Schemas

    private struct Asked {
        var question: Schemas.Question
        // By device. A question never changes, so neither does its token.
        var tokens: [String: String] = [:]
        var closing: Schemas.Closing?
        // The answer that closed it. The same one again is a success.
        var answerID: String?
    }

    private struct State {
        // Oldest first.
        var asked: [Asked] = []
        var answers = 0
    }

    // Whoever signs an answer.
    private struct Signer {
        var key: P256.Signing.PublicKey
        var isConfirmation: Bool
    }

    // The fields of docs/remote-protocol.md, Questions and answers: the Mac's clock alone ends one.
    public static let lifetime: TimeInterval = 600

    private let desk: PairingDesk
    private let events: EventLog
    private let now: @Sendable () -> Date
    private let state = Mutex(State())

    // `questions` were asked before anybody listened.
    init(
        _ questions: [Schemas.Question], desk: PairingDesk, events: EventLog, now: @escaping @Sendable () -> Date
    ) {
        self.desk = desk
        self.events = events
        self.now = now
        for question in questions { add(question, lasting: Self.lifetime) }
    }

    public var answerCount: Int { state.withLock { $0.answers } }

    // MARK: - The agent and the Mac

    // Asked now, whatever its times say. `lasting` is less for one that is about to end.
    public func ask(_ question: Schemas.Question, lasting lifetime: TimeInterval = FakeQuestions.lifetime) {
        add(question, lasting: lifetime)
        changed(question.id)
    }

    private func add(_ question: Schemas.Question, lasting lifetime: TimeInterval) {
        var question = question
        question.askedAt = Date(timeIntervalSince1970: now().timeIntervalSince1970.rounded(.down))
        question.expiresAt = question.askedAt + lifetime
        state.withLock { state in
            state.asked.removeAll { $0.question.id == question.id }
            state.asked.append(Asked(question: question))
        }
        // The Mac says it when nobody asks, too.
        Task { [weak self] in
            guard (try? await Task.sleep(for: .seconds(lifetime))) != nil else { return }
            self?.expire()
        }
    }

    // By the Mac without an answer, or by another device.
    public func close(
        _ id: String, as reason: Schemas.Closing.ReasonPayload.Known, by device: String? = nil,
        decision: Schemas.Decision? = nil
    ) {
        let closing = Schemas.Closing(
            reason: .init(reason), at: now(), by: device, decision: decision)
        let isClosed = state.withLock { state in
            guard let index = state.asked.firstIndex(where: { $0.question.id == id && $0.closing == nil }) else {
                return false
            }
            state.asked[index].closing = closing
            return true
        }
        if isClosed { changed(id) }
    }

    // The Mac kept it for a while and doesn't any more.
    public func forget(_ id: String) {
        state.withLock { $0.asked.removeAll { $0.question.id == id } }
        changed(id)
    }

    private func changed(_ id: String) { events.publish(.init(.questionChanged), .init(questionId: id)) }

    // MARK: - What iCloud would hold

    // Nil for a device without a sealing key, and once the question is closed.
    public func envelope(of id: String, for device: String) throws -> SealedEnvelope? {
        guard let key = desk.device(device)?.keys.sealing?.agreementKey else { return nil }
        let token = try state.withLock { state -> String? in
            guard let index = state.asked.firstIndex(where: { $0.question.id == id && $0.closing == nil }) else {
                return nil
            }
            return try token(at: index, for: device, in: &state)
        }
        return try token.map { SealedEnvelope(tokens: [try SealedToken.seal($0, to: key)]) }
    }

    public func closingEnvelope(of id: String, for device: String) throws -> SealedEnvelope? {
        guard let key = desk.device(device)?.keys.sealing?.agreementKey,
            let closing = state.withLock({ $0.asked.first { $0.question.id == id }?.closing })
        else { return nil }
        let token = try Schemas.ClosingClaims.token(
            Self.closing(closing, for: device), of: id, for: device, signedBy: desk.signingKey)
        return SealedEnvelope(tokens: [try SealedToken.seal(token, to: key)])
    }

    // An answer that came through iCloud.
    public func receive(_ sealed: String) throws {
        let keyID = try SignedToken.keyID(of: SealedToken.open(sealed, with: desk.sealingKey))
        guard let device = desk.signer(keyID), let keys = desk.device(device)?.keys else { throw Self.badToken() }
        _ = try answer(sealed, from: device, signers: Self.signers(keys), mustBeConfirmed: false)
    }

    // MARK: - The API

    // Open ones, oldest first, then those that ended.
    func entries(for caller: Caller) throws -> [Schemas.QuestionEntry] {
        expire()
        return try state.withLock { state in
            let order =
                state.asked.indices.filter { state.asked[$0].closing == nil }
                + state.asked.indices.filter { state.asked[$0].closing != nil }
            return try order.map { try entry(at: $0, for: caller, in: &state) }
        }
    }

    func entry(_ id: String, for caller: Caller) throws -> Schemas.QuestionEntry {
        expire()
        return try state.withLock { try entry(at: Self.index(of: id, in: $0), for: caller, in: &$0) }
    }

    func answer(_ sealed: String, to id: String, by caller: Caller, mustBeConfirmed: Bool) throws
        -> Schemas.QuestionEntry
    {
        var signers = desk.device(caller.id).map { Self.signers($0.keys) } ?? []
        if let key = caller.answerKey { signers.append(Signer(key: key, isConfirmation: false)) }
        if let key = caller.confirmationKey { signers.append(Signer(key: key, isConfirmation: true)) }
        let question = try answer(sealed, from: caller.id, signers: signers, mustBeConfirmed: mustBeConfirmed)
        guard question == id else { throw Self.badToken() }
        return try entry(id, for: caller)
    }

    func answer(_ answer: Schemas.BrowserAnswer, to id: String, by caller: Caller, isConfirmed: Bool) throws
        -> Schemas.QuestionEntry
    {
        guard isConfirmed || !answer.decision.isAllowed else {
            throw ProblemError(409, .notOffered, "This Allow needs a confirmation.")
        }
        try take(
            answer.decision, to: id, from: caller.id, answerID: nil, isConfirmed: isConfirmed,
            digest: { _, asked in answer.digest == (try Self.digest(of: asked.question)) })
        return try entry(id, for: caller)
    }

    // MARK: -

    private func expire() {
        let now = now()
        let ended = state.withLock { state in
            state.asked.indices.filter { state.asked[$0].closing == nil && now >= state.asked[$0].question.expiresAt }
                .map { index in
                    state.asked[index].closing = .init(
                        reason: .init(.expired), at: state.asked[index].question.expiresAt)
                    return state.asked[index].question.id
                }
        }
        for id in ended { changed(id) }
    }

    private static func signers(_ keys: Schemas.DeviceKeys) -> [Signer] {
        [
            keys.answer.signingKey.map { Signer(key: $0, isConfirmation: false) },
            keys.confirmation?.signingKey.map { Signer(key: $0, isConfirmation: true) },
        ].compactMap(\.self)
    }

    // The question's ID.
    private func answer(
        _ sealed: String, from device: String, signers: [Signer], mustBeConfirmed: Bool
    ) throws -> String {
        let claims: Schemas.AnswerClaims
        let signer: Signer
        do {
            let token = try SealedToken.open(sealed, with: desk.sealingKey)
            let keyID = try SignedToken.keyID(of: token)
            guard let found = signers.first(where: { $0.key.thumbprint == keyID }) else { throw Self.badToken() }
            signer = found
            claims = try TokenJSON.decode(
                Schemas.AnswerClaims.self, from: SignedToken.verify(token, type: TokenType.answer, by: signer.key))
        } catch {
            throw Self.badToken()
        }
        guard claims.iss == device, claims.aud == desk.signingKey.publicKey.thumbprint, (1...128) ~= claims.jti.count,
            signer.isConfirmation || !mustBeConfirmed
        else { throw Self.badToken() }
        try take(
            claims.decision, to: claims.question, from: device, answerID: claims.jti,
            isConfirmed: signer.isConfirmation,
            digest: { index, asked in asked.tokens[device].map(QuestionDigest.of) == claims.digest })
        return claims.question
    }

    private func take(
        _ decision: Schemas.GivenDecision, to id: String, from device: String, answerID: String?, isConfirmed: Bool,
        digest isShown: (Int, Asked) throws -> Bool
    ) throws {
        expire()
        let now = now()
        let isNew = try state.withLock { state in
            let index = try Self.index(of: id, in: state)
            let asked = state.asked[index]
            if let closing = asked.closing {
                if let answerID, asked.answerID == answerID { return false }
                throw Self.isOver(Self.closing(closing, for: device))
            }
            guard try isShown(index, asked) else {
                throw ProblemError(409, .questionChanged, "The answer was for another question.")
            }
            guard asked.question.offers(decision) else {
                throw ProblemError(409, .notOffered, "The question doesn’t offer this answer.")
            }
            guard !decision.isAllowed || isConfirmed || asked.question.quickAllow == decision.duration else {
                throw ProblemError(409, .notOffered, "This Allow needs a confirmation.")
            }
            state.answers += 1
            state.asked[index].answerID = answerID
            state.asked[index].closing = .init(
                reason: .init(decision.isAllowed ? .allowed : .denied), at: now, by: device,
                decision: .init(isAllowed: decision.isAllowed, duration: decision.duration))
            return true
        }
        if isNew { changed(id) }
    }

    private static func index(of id: String, in state: State) throws -> Int {
        guard let index = state.asked.firstIndex(where: { $0.question.id == id }) else {
            throw ProblemError(404, .noSuchQuestion, "The Mac no longer has this question.")
        }
        return index
    }

    private func entry(at index: Int, for caller: Caller, in state: inout State) throws -> Schemas.QuestionEntry {
        let closing = state.asked[index].closing.map { Self.closing($0, for: caller.id) }
        guard caller.kind != .browser else {
            let question = state.asked[index].question
            return .init(question: question, digest: try Self.digest(of: question), closing: closing)
        }
        let token = try token(at: index, for: caller.id, in: &state)
        return .init(
            question: state.asked[index].question, token: token, digest: QuestionDigest.of(token), closing: closing)
    }

    private func token(at index: Int, for device: String, in state: inout State) throws -> String {
        if let token = state.asked[index].tokens[device] { return token }
        let token = try Schemas.QuestionClaims.token(
            state.asked[index].question, for: device, signedBy: desk.signingKey)
        state.asked[index].tokens[device] = token
        return token
    }

    private static func digest(of question: Schemas.Question) throws -> String {
        QuestionDigest.of(String(decoding: try TokenJSON.encode(question), as: UTF8.self))
    }

    private static func closing(_ closing: Schemas.Closing, for device: String) -> Schemas.Closing {
        var closing = closing
        closing.isByCaller = closing.by == device
        return closing
    }

    private static func isOver(_ closing: Schemas.Closing) -> ProblemError {
        guard closing.reason.known != .expired else {
            return ProblemError(410, .questionExpired, "The question is over.")
        }
        var error = ProblemError(409, .questionClosed, "The question was already answered.")
        error.closing = closing
        return error
    }

    private static func badToken() -> ProblemError { ProblemError(400, .badToken, "The answer can’t be read.") }
}
