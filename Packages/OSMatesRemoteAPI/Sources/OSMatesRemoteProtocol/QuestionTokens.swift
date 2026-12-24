import CryptoKit
import Foundation
import OSMatesRemoteAPI

// Of the tokens in docs/remote-protocol.md, Questions and answers.
public enum TokenType {
    public static let question = "osmates-question+jwt"
    public static let closing = "osmates-closing+jwt"
    public static let answer = "osmates-answer+jwt"
}

// The names of records in iCloud.
public enum QuestionRecordName {
    public static func question(_ id: String) -> String { id }
    public static func closing(of question: String) -> String { "\(closingPrefix)\(question)" }
    // Nobody can foresee the answer's ID, so a removed device with the same Apple Account can't take the name first.
    public static func answer(_ id: String, to question: String) -> String { "answer-\(question)-\(id)" }

    // Nil for a record that isn't a closing.
    public static func questionClosed(by name: String) -> String? {
        name.hasPrefix(closingPrefix) ? String(name.dropFirst(closingPrefix.count)) : nil
    }

    private static let closingPrefix = "closing-"
}

public enum TokenJSON {
    public static func encode(_ value: some Encodable) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(value)
    }

    public static func decode<Value: Decodable>(_ type: Value.Type, from data: Data) throws(TokenFailure) -> Value {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        do { return try decoder.decode(type, from: data) } catch { throw .malformed }
    }

    // JSON allows spaces at its end, so the length of a sealed answer doesn't tell Allow from Don't Allow.
    static func padded(_ value: some Encodable, to block: Int = 512) throws -> Data {
        let data = try encode(value)
        return data + Data(repeating: 0x20, count: (block - data.count % block) % block)
    }
}

public enum QuestionDigest {
    public static func of(_ token: String) -> String { Data(SHA256.hash(data: Data(token.utf8))).base64URL }
}

extension Date {
    // Claims carry whole seconds.
    var claim: Int64 { Int64(timeIntervalSince1970.rounded(.down)) }
}

// MARK: - The Mac's side

extension Components.Schemas.QuestionClaims {
    // The question's dates must hold whole seconds, as JSON has them.
    public static func token(
        _ question: Components.Schemas.Question, for device: String, signedBy key: P256.Signing.PrivateKey
    ) throws -> String {
        let claims = Self(
            iss: key.publicKey.thumbprint, aud: device, jti: question.id, iat: question.askedAt.claim,
            exp: question.expiresAt.claim, question: question)
        return try SignedToken.sign(TokenJSON.encode(claims), type: TokenType.question, with: key)
    }
}

extension Components.Schemas.ClosingClaims {
    public static func token(
        _ closing: Components.Schemas.Closing, of question: String, for device: String,
        signedBy key: P256.Signing.PrivateKey
    ) throws -> String {
        let claims = Self(
            iss: key.publicKey.thumbprint, aud: device, jti: question, iat: closing.at.claim, closing: closing)
        return try SignedToken.sign(TokenJSON.encode(claims), type: TokenType.closing, with: key)
    }
}

// MARK: - The device's side

public enum QuestionReadingFailure: Error, Hashable, Sendable {
    case notForThisDevice
    case unknownMac
    case unreadable
    // The record's name isn't the question's: somebody moved the words to another record.
    case wrongRecord
}

public struct OpenedQuestion: Hashable, Sendable {
    public let question: Components.Schemas.Question
    public let macID: String
    // Of the token as this device got it, which the answer names.
    public let digest: String
    public let token: String
}

public struct OpenedClosing: Hashable, Sendable {
    public let questionID: String
    public let macID: String
    public let closing: Components.Schemas.Closing
}

// Reads what a paired Mac signed for this device. It holds no key of the device.
public struct QuestionReader: Sendable {
    public struct Mac: Sendable {
        public var signingKey: P256.Signing.PublicKey
        // This device's, as that Mac knows it.
        public var deviceID: String

        public init(signingKey: P256.Signing.PublicKey, deviceID: String) {
            self.signingKey = signingKey
            self.deviceID = deviceID
        }
    }

    // By the Mac's ID.
    private let macs: [String: Mac]

    public init(macs: [Mac]) {
        self.macs = Dictionary(macs.map { ($0.signingKey.thumbprint, $0) }) { first, _ in first }
    }

    public func question(token: String) throws(QuestionReadingFailure) -> OpenedQuestion {
        let (claims, macID) = try verified(
            token, as: Components.Schemas.QuestionClaims.self, type: TokenType.question
        ) { ($0.iss, $0.aud) }
        guard claims.jti == claims.question.id else { throw .wrongRecord }
        return OpenedQuestion(
            question: claims.question, macID: macID, digest: QuestionDigest.of(token), token: token)
    }

    public func closing(token: String) throws(QuestionReadingFailure) -> OpenedClosing {
        let (claims, macID) = try verified(
            token, as: Components.Schemas.ClosingClaims.self, type: TokenType.closing
        ) { ($0.iss, $0.aud) }
        return OpenedClosing(questionID: claims.jti, macID: macID, closing: claims.closing)
    }

    public func question(
        in envelope: SealedEnvelope, named name: String, with key: some SealingKey
    ) throws(QuestionReadingFailure) -> OpenedQuestion {
        let opened = try question(token: Self.token(in: envelope, with: key))
        guard QuestionRecordName.question(opened.question.id) == name else { throw .wrongRecord }
        return opened
    }

    public func closing(
        in envelope: SealedEnvelope, named name: String, with key: some SealingKey
    ) throws(QuestionReadingFailure) -> OpenedClosing {
        let opened = try closing(token: Self.token(in: envelope, with: key))
        guard QuestionRecordName.closing(of: opened.questionID) == name else { throw .wrongRecord }
        return opened
    }

    private static func token(
        in envelope: SealedEnvelope, with key: some SealingKey
    ) throws(QuestionReadingFailure) -> String {
        let token: String?
        do { token = try envelope.open(with: key) } catch { throw .unreadable }
        guard let token else { throw .notForThisDevice }
        return token
    }

    private func verified<Claims: Decodable>(
        _ token: String, as claims: Claims.Type, type: String, _ parties: (Claims) -> (iss: String, aud: String)
    ) throws(QuestionReadingFailure) -> (Claims, macID: String) {
        let macID: String
        do { macID = try SignedToken.keyID(of: token) } catch { throw .unreadable }
        guard let mac = macs[macID] else { throw .unknownMac }
        let read: Claims
        do {
            read = try TokenJSON.decode(claims, from: try SignedToken.verify(token, type: type, by: mac.signingKey))
        } catch {
            throw .unreadable
        }
        let (iss, aud) = parties(read)
        // Without this, one paired device could seal its own token again for another.
        guard iss == macID, aud == mac.deviceID else { throw .notForThisDevice }
        return (read, macID)
    }
}

// An answer before it is signed and sealed. It is made once and sent by every way: another one would be another answer.
public struct UnsignedAnswer: Sendable {
    public let id: String
    private let token: SignedToken
    private let macKey: P256.KeyAgreement.PublicKey

    public init(
        _ decision: Components.Schemas.GivenDecision, to question: String, digest: String, macID: String,
        macKey: P256.KeyAgreement.PublicKey, from deviceID: String, keyID: String, at now: Date,
        id: String = UUID().uuidString.lowercased()
    ) throws {
        self.id = id
        self.macKey = macKey
        let claims = Components.Schemas.AnswerClaims(
            iss: deviceID, aud: macID, jti: id, iat: now.claim, question: question, digest: digest, decision: decision)
        token = try SignedToken(TokenJSON.padded(claims), type: TokenType.answer, keyID: keyID)
    }

    public var signingInput: Data { token.input }

    // `signature` is the raw 64 bytes.
    public func sealed(_ signature: Data) throws -> String {
        try SealedToken.seal(token.signed(signature), to: macKey)
    }
}
