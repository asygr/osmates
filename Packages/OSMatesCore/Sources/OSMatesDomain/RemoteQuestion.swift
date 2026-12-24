import CryptoKit
import Foundation

// What a device is asked, as the remote API's document has it (docs/remote-protocol.md section 9). osmatesd signs this
// JSON, so it has its own types for it (ADR-0266), and a test holds them to the document's.
public struct RemoteQuestion: Codable, Hashable, Sendable {
    public static let lifetime = ApprovalRequest.lifetime
    // The agent whose question would be one more is refused.
    public static let mostPending = 64

    public enum Kind: String, Codable, Hashable, Sendable, CaseIterable {
        case useMachine, useAgain, createMachines, copyFile, readFile, deleteMachine, forwardPorts, reachAddress
    }

    public enum Risk: String, Codable, Hashable, Sendable { case ordinary, confirm }

    // A part of a sentence, and whose words it is when OSMates didn't write it.
    public struct Part: Codable, Hashable, Sendable {
        public enum Source: String, Codable, Hashable, Sendable { case guest, agent }

        public var text: String
        public var quotes: Source?

        public init(_ text: String, quotes: Source? = nil) {
            self.text = text
            self.quotes = quotes
        }
    }

    public struct Asker: Codable, Hashable, Sendable {
        public var name: String
        public var identity: String
        public var signer: String?
        public var reportedName: String?
        // The Mac it runs on, when it isn't this one.
        public var device: String?
    }

    public struct ScopeOffer: Codable, Hashable, Sendable {
        public var scope: AgentScope
        public var title: String
    }

    public struct DurationOffer: Codable, Hashable, Sendable {
        public var duration: GrantDuration
        public var title: String

        init(_ duration: GrantDuration) {
            self.duration = duration
            title = duration.title
        }
    }

    public struct Share: Codable, Hashable, Sendable {
        public var folder: String
        public var isReadOnly: Bool
    }

    public struct Access: Codable, Hashable, Sendable {
        public var needed: [ScopeOffer]
        public var offered: [ScopeOffer]
        public var administrator: String?
        public var shares: [Share]?
    }

    public struct Restoring: Codable, Hashable, Sendable {
        public struct Grant: Codable, Hashable, Sendable {
            public var machineName: String?
            public var scopes: [ScopeOffer]
            public var shares: [Share]?
            public var duration: DurationOffer?
        }

        public var restores: [Grant]
    }

    public struct Copying: Codable, Hashable, Sendable {
        public enum Direction: String, Codable, Hashable, Sendable { case toMachine, toMac }

        public var direction: Direction
        public var macPath: String
        public var guestPath: String
        public var folder: String?
    }

    public struct Reading: Codable, Hashable, Sendable {
        public var path: String
        public var purpose: [Part]
    }

    public struct Deleting: Codable, Hashable, Sendable { public var snapshotCount: Int }

    public struct Forwarding: Codable, Hashable, Sendable {
        public struct Forward: Codable, Hashable, Sendable {
            public var transport: String
            public var macPort: Int
            public var guestAddress: String?
            public var guestPort: Int
        }

        public var forwards: [Forward]
    }

    public struct Reaching: Codable, Hashable, Sendable {
        public var destination: String
        public var transport: String?
        public var ports: String?
        public var reason: [Part]?
    }

    public var id: String
    public var kind: Kind
    // Never a path, an address or the agent's reason: a notification shows it.
    public var title: String
    public var summary: [Part]
    public var agent: Asker
    public var machineId: String?
    public var machineName: String?
    public var durations: [DurationOffer]?
    public var risk: Risk
    public var quickAllow: RemoteDecision?
    public var askedAt: Date
    public var expiresAt: Date
    public var useMachine: Access?
    public var createMachines: Access?
    public var useAgain: Restoring?
    public var copyFile: Copying?
    public var readFile: Reading?
    public var deleteMachine: Deleting?
    public var forwardPorts: Forwarding?
    public var reachAddress: Reaching?
}

// What a person answers. A member this version doesn't know refuses the answer: it may narrow an Allow.
public struct RemoteDecision: Codable, Hashable, Sendable {
    public var isAllowed: Bool
    public var scopes: [AgentScope]?
    public var duration: GrantDuration?

    public static let deny = RemoteDecision(isAllowed: false)

    public init(isAllowed: Bool, scopes: [AgentScope]? = nil, duration: GrantDuration? = nil) {
        self.isAllowed = isAllowed
        self.scopes = scopes
        self.duration = duration
    }

    // What the person at the Mac, or a client of today's, answered to the question.
    public init(_ answer: ApprovalAnswer, to subject: ApprovalSubject) {
        guard case .allow(let duration, let scopes, let folder, _) = answer else {
            self = .deny
            return
        }
        switch subject {
        case .grant: self.init(isAllowed: true, scopes: scopes.sorted(), duration: duration ?? .session)
        case .copy: self.init(isAllowed: true, duration: folder == nil ? nil : duration ?? .session)
        case .hostFile, .deleteMachine, .useAgain, .forward, .egress: self.init(isAllowed: true)
        }
    }

    // The order of scopes, and an empty list or none, say nothing.
    func means(_ other: RemoteDecision) -> Bool {
        isAllowed == other.isAllowed && duration == other.duration
            && Set(scopes ?? []) == Set(other.scopes ?? [])
    }

    enum CodingKeys: String, CodingKey, CaseIterable { case isAllowed, scopes, duration }

    public init(from decoder: any Decoder) throws {
        try decoder.refuseMembers(but: CodingKeys.self)
        let container = try decoder.container(keyedBy: CodingKeys.self)
        isAllowed = try container.decode(Bool.self, forKey: .isAllowed)
        scopes = try container.decodeIfPresent([AgentScope].self, forKey: .scopes)
        duration = try container.decodeIfPresent(GrantDuration.self, forKey: .duration)
    }
}

// How a question ended, as one device is told.
public struct RemoteClosing: Codable, Hashable, Sendable {
    public enum Reason: String, Codable, Hashable, Sendable { case allowed, denied, expired, withdrawn, replaced }

    public var reason: Reason
    public var at: Date
    // The device or browser that answered. Nil for the Mac itself.
    public var by: String?
    public var isByCaller: Bool?
    public var decision: RemoteDecision?
    public var replacedBy: String?

    public init(
        reason: Reason, at: Date, by: String? = nil, isByCaller: Bool? = nil, decision: RemoteDecision? = nil,
        replacedBy: String? = nil
    ) {
        self.reason = reason
        self.at = at.wholeSeconds
        self.by = by
        self.isByCaller = isByCaller
        self.decision = decision
        self.replacedBy = replacedBy
    }
}

// A question as one device or browser reads it.
public struct RemoteQuestionEntry: Codable, Hashable, Sendable {
    public var question: RemoteQuestion
    // Nil for a browser, which has no key to check it with.
    public var token: String?
    // Of the token, or for a browser of the question.
    public var digest: String
    public var closing: RemoteClosing?
}

// How an answer came, which decides what its signature may be.
public enum RemoteAnswerWay: String, Codable, Hashable, Sendable {
    // `answerQuestion`: Don't Allow, and exactly the quick Allow.
    case answer
    // `confirmAnswer`: any Allow the question offers, by the confirmation key.
    case confirmed
    case cloud
}

struct QuestionClaims: Codable, Hashable, Sendable {
    var iss: String
    var aud: String
    var jti: String
    var iat: Int64
    var exp: Int64
    var question: RemoteQuestion
}

struct ClosingClaims: Codable, Hashable, Sendable {
    var iss: String
    var aud: String
    var jti: String
    var iat: Int64
    var closing: RemoteClosing
}

public struct AnswerClaims: Codable, Hashable, Sendable {
    public var iss: String
    public var aud: String
    // The answer's own.
    public var jti: String
    public var iat: Int64
    public var question: String
    // Of the token the device got.
    public var digest: String
    public var decision: RemoteDecision

    public init(
        iss: String, aud: String, jti: String, iat: Int64, question: String, digest: String, decision: RemoteDecision
    ) {
        self.iss = iss
        self.aud = aud
        self.jti = jti
        self.iat = iat
        self.question = question
        self.digest = digest
        self.decision = decision
    }

    enum CodingKeys: String, CodingKey, CaseIterable { case iss, aud, jti, iat, question, digest, decision }

    public init(from decoder: any Decoder) throws {
        try decoder.refuseMembers(but: CodingKeys.self)
        let container = try decoder.container(keyedBy: CodingKeys.self)
        iss = try container.decode(String.self, forKey: .iss)
        aud = try container.decode(String.self, forKey: .aud)
        jti = try container.decode(String.self, forKey: .jti)
        iat = try container.decode(Int64.self, forKey: .iat)
        question = try container.decode(String.self, forKey: .question)
        digest = try container.decode(String.self, forKey: .digest)
        decision = try container.decode(RemoteDecision.self, forKey: .decision)
    }
}

public enum QuestionToken {
    public static let question = "osmates-question+jwt"
    public static let closing = "osmates-closing+jwt"
    public static let answer = "osmates-answer+jwt"

    // JSON may end in spaces, so that the length of what is sealed doesn't tell Allow from Don't Allow.
    static let block = 512

    public static func encode(_ value: some Encodable) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(value)
    }

    public static func payload(_ claims: some Encodable) throws -> Data {
        let json = try encode(claims)
        return json + Data(repeating: UInt8(ascii: " "), count: (block - json.count % block) % block)
    }

    static func claims<Claims: Decodable>(_ type: Claims.Type, from payload: Data) throws(JOSE.Problem) -> Claims {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let claims = try? decoder.decode(type, from: payload) else {
            throw .malformed("the claims are not what they should be")
        }
        guard JOSE.namesEachMemberOnce(payload) else { throw .malformed("the claims name a member twice") }
        return claims
    }

    public static func digest(of token: String) -> String {
        Base64URL.encode(Data(SHA256.hash(data: Data(token.utf8))))
    }
}

private struct AnyMember: CodingKey {
    var stringValue: String
    var intValue: Int? { nil }
    init(stringValue: String) { self.stringValue = stringValue }
    init?(intValue: Int) { nil }
}

extension Decoder {
    fileprivate func refuseMembers<Keys: CodingKey & CaseIterable>(but keys: Keys.Type) throws {
        let known = Set(Keys.allCases.map(\.stringValue))
        guard
            let other = try container(keyedBy: AnyMember.self).allKeys.first(where: { !known.contains($0.stringValue) })
        else { return }
        throw DecodingError.dataCorrupted(
            DecodingError.Context(codingPath: codingPath + [other], debugDescription: "a member nobody knows"))
    }
}
