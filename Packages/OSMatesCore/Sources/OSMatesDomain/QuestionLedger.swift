import CryptoKit
import Foundation

// The questions as the person's devices have them. AgentAccess decides who answered first; this keeps what each device
// was sent, so that an answer counts only for the very words it got (docs/remote-protocol.md section 9).
public struct QuestionLedger: Sendable {
    struct Entry: Sendable {
        var approval: ApprovalRequest
        var question: RemoteQuestion
        // As signed for each device. An answer names the digest of its own.
        var tokens: [RemoteDeviceID: String] = [:]
        var closing: RemoteClosing?
        var closedBy: DeviceReference?
        // Of the answer that closed it.
        var digest: String?
        // Signed for each device.
        var closings: [RemoteDeviceID: String] = [:]
    }

    public enum Refusal: Error, Hashable, Sendable {
        // Can't be opened, isn't for this Mac, or is signed by a key that may not say this.
        case badToken
        case noSuchQuestion
        case closed(RemoteClosing)
        case expired
        // The answer is to other words than this device was sent.
        case changed
        case notOffered
    }

    public struct Answer: Hashable, Sendable {
        public var question: String
        public var approval: ApprovalRequest
        public var decision: RemoteDecision
        public var device: DeviceReference
        public var isConfirmed: Bool
        public var digest: String
    }

    public enum Verdict: Hashable, Sendable {
        case take(Answer)
        // The answer that closed the question, once more by the same way or the other.
        case taken(String)
    }

    // The oldest first.
    private(set) var entries: [Entry] = []
    private var sequence: UInt64 = 0

    public init() {}

    private func index(_ id: String) -> Int? { entries.firstIndex { $0.question.id == id } }

    // MARK: - What agents ask

    // A question never changes: other words close the old one, and come under another ID.
    // The IDs of the questions that came or closed, each told once.
    @discardableResult
    public mutating func follow(_ asked: [AskedQuestion], at sequence: UInt64, now: Date) -> [String] {
        guard sequence >= self.sequence else { return [] }
        let before = Dictionary(uniqueKeysWithValues: entries.map { ($0.question.id, $0.closing == nil) })
        self.sequence = sequence
        for one in asked { follow(one, now: now) }
        let known = Set(asked.map(\.request.id))
        for index in entries.indices where entries[index].closing == nil && !known.contains(entries[index].approval.id)
        {
            entries[index].closing = RemoteClosing(reason: .withdrawn, at: now)
        }
        let changed = entries.filter { before[$0.question.id] != ($0.closing == nil) }.map(\.question.id)
        entries.removeAll { $0.closing != nil && now >= $0.question.expiresAt + RemoteQuestion.lifetime }
        return changed
    }

    private mutating func follow(_ asked: AskedQuestion, now: Date) {
        let request = asked.request
        let versions = entries.indices.filter { entries[$0].approval.id == request.id }
        let open = versions.last { entries[$0].closing == nil }
        guard request.state == .pending else {
            guard let open else { return }
            entries[open].approval = request
            entries[open].closing = RemoteClosing(request.closing, at: now)
            entries[open].closedBy = request.closing?.by
            entries[open].digest = request.closing?.digest
            return
        }
        guard let open else {
            // The first came as it was asked, and one that closed stays closed.
            guard versions.isEmpty else { return }
            entries.append(
                Entry(
                    approval: request,
                    question: RemoteQuestion(asked, id: request.id.rawValue, askedAt: request.createdAt)))
            return
        }
        let was = entries[open].question
        let same = RemoteQuestion(asked, id: was.id, askedAt: was.askedAt)
        guard same != was else {
            entries[open].approval = request
            return
        }
        let next = RemoteQuestion(asked, id: "\(request.id)-\(versions.count + 1)", askedAt: now)
        entries[open].closing = RemoteClosing(reason: .replaced, at: now, replacedBy: next.id)
        entries.append(Entry(approval: request, question: next))
    }

    // MARK: - What devices read

    // Those that wait, the oldest first, then the others, the last one closed first.
    public mutating func list(
        for device: RemoteDeviceID, signedBy key: some JOSESigningKey
    ) throws -> [RemoteQuestionEntry] {
        let waiting = entries.filter { $0.closing == nil }.map(\.question.id)
        let closed = entries.filter { $0.closing != nil }.reversed()
            .sorted { ($0.closing?.at ?? .distantPast) > ($1.closing?.at ?? .distantPast) }.map(\.question.id)
        return try (waiting + closed).compactMap { try entry($0, for: device, signedBy: key) }
    }

    public mutating func entry(
        _ id: String, for device: RemoteDeviceID, signedBy key: some JOSESigningKey
    ) throws -> RemoteQuestionEntry? {
        guard let index = index(id) else { return nil }
        guard !device.isPasskey else { return try browserEntry(index, for: device) }
        let token = try token(index, for: device, signedBy: key)
        return RemoteQuestionEntry(
            question: entries[index].question, token: token, digest: QuestionToken.digest(of: token),
            closing: Self.closing(of: entries[index], for: device))
    }

    private func browserEntry(_ index: Int, for passkey: RemoteDeviceID) throws -> RemoteQuestionEntry {
        RemoteQuestionEntry(
            question: entries[index].question, token: nil, digest: try Self.digest(of: entries[index].question),
            closing: Self.closing(of: entries[index], for: passkey))
    }

    private static func digest(of question: RemoteQuestion) throws -> String {
        QuestionToken.digest(of: String(decoding: try QuestionToken.encode(question), as: UTF8.self))
    }

    // Made once: another signature of the same words would have another digest.
    private mutating func token(
        _ index: Int, for device: RemoteDeviceID, signedBy key: some JOSESigningKey
    ) throws -> String {
        let entry = entries[index]
        if let token = entry.tokens[device] { return token }
        let claims = QuestionClaims(
            iss: JWK(key.publicKey).thumbprint, aud: device.rawValue, jti: entry.question.id,
            iat: Int64(entry.question.askedAt.timeIntervalSince1970),
            exp: Int64(entry.question.expiresAt.timeIntervalSince1970), question: entry.question)
        let token = try CompactJWS.sign(QuestionToken.payload(claims), type: QuestionToken.question, with: key)
        entries[index].tokens[device] = token
        return token
    }

    private static func closing(of entry: Entry, for device: RemoteDeviceID) -> RemoteClosing? {
        guard var closing = entry.closing else { return nil }
        if let by = entry.closedBy { closing.isByCaller = by.id == device }
        return closing
    }

    public func closing(of id: String, for device: RemoteDeviceID) -> RemoteClosing? {
        index(id).flatMap { Self.closing(of: entries[$0], for: device) }
    }

    // It was removed, or has new keys: what it was sent counts no more.
    public mutating func forget(_ device: RemoteDeviceID) {
        for index in entries.indices {
            entries[index].tokens[device] = nil
            entries[index].closings[device] = nil
        }
    }

    // MARK: - What a device answers

    // `caller` is the device whose connection brought it. Nil for iCloud, which anyone with the account can write to.
    public func judge(
        _ sealed: String, by way: RemoteAnswerWay, from caller: RemoteDeviceID?, devices: [PairedDevice],
        keys: MacRemoteKeys, now: Date
    ) throws(Refusal) -> Verdict {
        let token: String
        let signer: (device: PairedDevice, key: P256.Signing.PublicKey, isConfirmation: Bool)
        let claims: AnswerClaims
        do {
            token = try CompactJWE.open(sealed, with: keys.sealing)
            guard let found = Self.signer(try CompactJWS.keyID(of: token), among: devices) else {
                throw Refusal.badToken
            }
            signer = found
            claims = try QuestionToken.claims(
                AnswerClaims.self, from: CompactJWS.verify(token, type: QuestionToken.answer, by: signer.key))
        } catch {
            throw .badToken
        }
        let device = signer.device
        guard claims.iss == device.id.rawValue, claims.aud == keys.macID, (1...128).contains(claims.jti.utf8.count),
            caller == nil || caller == device.id
        else { throw .badToken }
        switch way {
        case .answer: guard !signer.isConfirmation else { throw .badToken }
        case .confirmed: guard signer.isConfirmation else { throw .badToken }
        case .cloud: break
        }

        return try judge(
            Given(
                question: claims.question, decision: claims.decision, shown: claims.digest,
                device: device.reference, isConfirmed: signer.isConfirmation,
                digest: QuestionToken.digest(of: token)), now: now)
    }

    // A browser signs no answer: its session says who it is, and osmatesd knows whether the passkey confirmed it.
    public func judge(
        _ decision: RemoteDecision, digest: String, to question: String, from passkey: DeviceReference,
        isConfirmed: Bool, now: Date
    ) throws(Refusal) -> Verdict {
        guard let said = try? QuestionToken.encode(decision) else { throw .badToken }
        return try judge(
            Given(
                question: question, decision: decision, shown: digest, device: passkey, isConfirmed: isConfirmed,
                digest: QuestionToken.digest(of: "\(passkey.id) \(digest) \(String(decoding: said, as: UTF8.self))")),
            now: now)
    }

    private struct Given {
        var question: String
        var decision: RemoteDecision
        // The digest of what the device was sent, by its answer.
        var shown: String
        var device: DeviceReference
        var isConfirmed: Bool
        // Of the answer itself.
        var digest: String
    }

    private func judge(_ given: Given, now: Date) throws(Refusal) -> Verdict {
        guard let index = index(given.question) else { throw .noSuchQuestion }
        let entry = entries[index]
        if let closing = Self.closing(of: entry, for: given.device.id) {
            if entry.digest == given.digest, entry.closedBy?.id == given.device.id { return .taken(given.question) }
            if closing.reason == .expired { throw .expired }
            throw .closed(closing)
        }
        // This Mac's clock decides. The device's own time counts for nothing.
        guard now < entry.question.expiresAt else { throw .expired }
        let sent =
            given.device.id.isPasskey
            ? try? Self.digest(of: entry.question)
            : entry.tokens[given.device.id].map { QuestionToken.digest(of: $0) }
        guard let sent, sent == given.shown else { throw .changed }
        guard entry.question.offers(given.decision) else { throw .notOffered }
        if given.decision.isAllowed, !given.isConfirmed {
            guard entry.question.quickAllow?.means(given.decision) == true else { throw .notOffered }
        }
        return .take(
            Answer(
                question: given.question, approval: entry.approval, decision: given.decision, device: given.device,
                isConfirmed: given.isConfirmed, digest: given.digest))
    }

    private static func signer(
        _ keyID: String, among devices: [PairedDevice]
    ) -> (device: PairedDevice, key: P256.Signing.PublicKey, isConfirmation: Bool)? {
        for device in devices {
            for (jwk, isConfirmation) in [(device.keys.answer, false), (device.keys.confirmation, true)] {
                if let jwk, jwk.thumbprint == keyID, let key = try? jwk.signingKey() {
                    return (device, key, isConfirmation)
                }
            }
        }
        return nil
    }
}

extension RemoteClosing {
    init(_ closing: ApprovalClosing?, at now: Date) {
        let reason: Reason =
            switch closing?.reason {
            case .allowed: .allowed
            case .denied: .denied
            case .expired: .expired
            case .withdrawn, nil: .withdrawn
            }
        self.init(
            reason: reason, at: closing?.at ?? now, by: closing?.by.map { GuestText.escaped($0.name) },
            decision: closing?.decision)
    }
}

// MARK: - What goes to iCloud

public enum CloudRecordKind: String, Codable, Hashable, Sendable, CaseIterable {
    case question = "Question"
    case closing = "Closing"
    case answer = "Answer"
}

public enum CloudRecordName {
    public static func question(_ id: String) -> String { id }
    public static func closing(of question: String) -> String { "closing-\(question)" }
    // Nobody can foresee the answer's ID, so nobody can take the name first.
    public static func answer(_ id: String, to question: String) -> String { "answer-\(question)-\(id)" }
}

// What a record holds: a JSON array with a JWE for each reader, each naming its reader's key.
public struct CloudEnvelope: Hashable, Sendable {
    // More than 64 devices' questions, and far less than a record may hold.
    static let longest = 1 << 19
    static let mostTokens = 128

    public var tokens: [String]

    public init(tokens: [String]) { self.tokens = tokens }

    public init(data: Data) throws(JOSE.Problem) {
        guard data.count <= Self.longest, let tokens = try? JSONDecoder().decode([String].self, from: data),
            tokens.count <= Self.mostTokens
        else { throw .malformed("the record is not a list of tokens") }
        self.tokens = tokens
    }

    public func data() throws -> Data { try QuestionToken.encode(tokens) }
}

// A token for each device that reads it, not sealed yet: sealing twice gives other bytes.
public struct CloudCopy: Hashable, Sendable {
    public struct Reader: Hashable, Sendable {
        public var key: JWK
        public var token: String
    }

    public var kind: CloudRecordKind
    public var question: String
    public var readers: [Reader]

    public var name: String {
        kind == .closing ? CloudRecordName.closing(of: question) : CloudRecordName.question(question)
    }

    public func sealed() throws -> CloudEnvelope {
        CloudEnvelope(tokens: try readers.map { try CompactJWE.seal($0.token, to: $0.key.agreementKey()) })
    }
}

extension QuestionLedger {
    // A question while it waits, and its closing after that.
    public mutating func copies(
        for devices: [PairedDevice], signedBy key: some JOSESigningKey
    ) throws -> [CloudCopy] {
        try entries.indices.map { index in
            let isClosed = entries[index].closing != nil
            var readers: [CloudCopy.Reader] = []
            for device in devices {
                guard let sealing = device.keys.sealing else { continue }
                let token =
                    try isClosed
                    ? closingToken(index, for: device.id, signedBy: key) : token(index, for: device.id, signedBy: key)
                readers.append(.init(key: sealing, token: token))
            }
            return CloudCopy(
                kind: isClosed ? .closing : .question, question: entries[index].question.id, readers: readers)
        }
    }

    private mutating func closingToken(
        _ index: Int, for device: RemoteDeviceID, signedBy key: some JOSESigningKey
    ) throws -> String {
        if let token = entries[index].closings[device] { return token }
        let closing = Self.closing(of: entries[index], for: device) ?? RemoteClosing(reason: .withdrawn, at: .now)
        let token = try Self.token(closing, of: entries[index].question.id, for: device, signedBy: key)
        entries[index].closings[device] = token
        return token
    }

    // Of a question an osmatesd before this one wrote, whose agent went with it.
    public static func withdrawn(
        _ question: String, at now: Date, for devices: [PairedDevice], signedBy key: some JOSESigningKey
    ) throws -> CloudCopy {
        let closing = RemoteClosing(reason: .withdrawn, at: now)
        return CloudCopy(
            kind: .closing, question: question,
            readers: try devices.compactMap { device in
                guard let sealing = device.keys.sealing else { return nil }
                return .init(key: sealing, token: try token(closing, of: question, for: device.id, signedBy: key))
            })
    }

    private static func token(
        _ closing: RemoteClosing, of question: String, for device: RemoteDeviceID, signedBy key: some JOSESigningKey
    ) throws -> String {
        let claims = ClosingClaims(
            iss: JWK(key.publicKey).thumbprint, aud: device.rawValue, jti: question,
            iat: Int64(closing.at.timeIntervalSince1970), closing: closing)
        return try CompactJWS.sign(QuestionToken.payload(claims), type: QuestionToken.closing, with: key)
    }
}
