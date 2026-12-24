import CryptoKit
import Foundation

// A caller's request to the remote API as osmatesd decides on it: what the document says of the operation, and
// what the request proves. The helper has read it, and osmatesd never sees its body
// (docs/remote-protocol.md sections 7, 8 and 13).
public struct DeviceRequest: Codable, Hashable, Sendable {
    // A paired device, or the passkey a browser is signed in with.
    public var device: RemoteDeviceID
    // A browser's, which the helper opened when the person signed in.
    public var session: UUID?
    public var address: String
    public var operation: String
    public var method: String
    // The path with its query, as it was sent.
    public var target: String
    // SHA-256 of the body. Nil without one, and for an upload, whose body is a stream.
    public var bodyDigest: Data?
    public var machine: String?
    public var needsConfirmation: Bool
    // The Idempotency-Key, where the operation takes one.
    public var key: String?
    public var isAudited: Bool
    public var signature: DeviceSignature?

    public init(
        device: RemoteDeviceID, session: UUID? = nil, address: String, operation: String, method: String,
        target: String,
        bodyDigest: Data? = nil, machine: String? = nil, needsConfirmation: Bool = false, key: String? = nil,
        isAudited: Bool = true, signature: DeviceSignature? = nil
    ) {
        self.device = device
        self.session = session
        self.address = address
        self.operation = operation
        self.method = method
        self.target = target
        self.bodyDigest = bodyDigest
        self.machine = machine
        self.needsConfirmation = needsConfirmation
        self.key = key
        self.isAudited = isAudited
        self.signature = signature
    }

    // What a nonce and an Idempotency-Key stand for. Keyed, since most of a request can be guessed from a plain hash.
    public func fingerprint(_ key: SymmetricKey) -> Data {
        var code = HMAC<SHA256>(key: key)
        code.update(data: Data("\(method) \(target)\n".utf8))
        code.update(data: bodyDigest ?? Data())
        return Data(code.finalize())
    }
}

// The RFC 9421 signature of a request, whose parts the helper checked against the request.
public struct DeviceSignature: Codable, Hashable, Sendable {
    public var nonce: String
    // The thumbprints of the key that signed and of the Mac it signed for, by its own word.
    public var keyID: String
    public var macID: String
    // The signature base, section 2.5.
    public var signed: Data
    // r and s, 64 bytes.
    public var signature: Data

    public init(nonce: String, keyID: String, macID: String, signed: Data, signature: Data) {
        self.nonce = nonce
        self.keyID = keyID
        self.macID = macID
        self.signed = signed
        self.signature = signature
    }

    public func isValid(for key: JWK) -> Bool {
        guard let key = try? key.signingKey(),
            let signature = try? P256.Signing.ECDSASignature(rawRepresentation: signature)
        else { return false }
        return key.isValidSignature(signature, for: signed)
    }
}

// An answer as it was sent, which the same request with the same Idempotency-Key gets again.
public struct DeviceAnswer: Codable, Hashable, Sendable {
    public struct Field: Codable, Hashable, Sendable {
        public var name: String
        public var value: String

        public init(name: String, value: String) {
            self.name = name
            self.value = value
        }
    }

    public var status: Int
    public var fields: [Field]
    public var body: Data

    public init(status: Int, fields: [Field], body: Data) {
        self.status = status
        self.fields = fields
        self.body = body
    }
}

public enum DeviceAdmission: Codable, Hashable, Sendable {
    // Runs, and its end is told by this ID.
    case run(UUID)
    case again(DeviceAnswer)
    // A new nonce for this request, with the thumbprints of the key that has to sign it and of this Mac.
    case confirm(nonce: String, keyID: String, macID: String)
    // What a browser's passkey has to sign. The same request then runs once.
    case confirmWithPasskey(PasskeyChallenge)
    case refused(DeviceRefusalReason)
}

// Why osmatesd refuses the remote API something, which the helper answers with the contract's code.
public enum DeviceRefusalReason: Error, Codable, Hashable, Sendable {
    case notPaired, turnedOff
    case confirmationImpossible
    // A browser's confirmation that came too late or twice, or didn't check out.
    case ticketExpired
    case passkeyInvalid(WebAuthn.Problem)
    case keyReused, keyInUse
    // An earlier request with this key was cut off, and may have been carried out.
    case outcomeUnknown
    case auditUnavailable, notKept
    // A change without the request it belongs to, as when osmatesd started again in the middle of one.
    case notAdmitted
    case pairingClosed, pairingSecretWrong, pairingBusy, commitmentBroken, noSuchPairing
    case deviceKeyTaken, notAnIPhone, unreadable
    case tooSoon(seconds: Int)
    case noSuchQuestion, questionExpired, questionChanged, notOffered, badToken
    case questionClosed(RemoteClosing)

    public init(_ refusal: QuestionLedger.Refusal) {
        self =
            switch refusal {
            case .badToken: .badToken
            case .noSuchQuestion: .noSuchQuestion
            case .closed(let closing): .questionClosed(closing)
            case .expired: .questionExpired
            case .changed: .questionChanged
            case .notOffered: .notOffered
            }
    }

    public init(_ problem: DevicePairingDesk.Problem) {
        self =
            switch problem {
            case .closed: .pairingClosed
            case .secretWrong: .pairingSecretWrong
            case .busy: .pairingBusy
            case .keyInUse: .deviceKeyTaken
            case .commitmentBroken: .commitmentBroken
            case .noSuchPairing: .noSuchPairing
            case .unreadable: .unreadable
            case .tooSoon(let seconds): .tooSoon(seconds: seconds)
            }
    }

    // As the trail names it: the contract's code, or more where that is only `internalError`.
    public var name: String {
        switch self {
        case .notPaired: "deviceNotPaired"
        case .confirmationImpossible: "confirmationInvalid"
        case .keyReused: "idempotencyKeyReused"
        case .keyInUse: "idempotencyKeyInUse"
        case .deviceKeyTaken: "keyInUse"
        case .unreadable: "invalidRequest"
        case .tooSoon: "tooManyRequests"
        case .questionClosed: "questionClosed"
        case .passkeyInvalid: "passkeyInvalid"
        case .turnedOff, .ticketExpired, .outcomeUnknown, .auditUnavailable, .notKept, .notAdmitted, .pairingClosed,
            .pairingSecretWrong, .pairingBusy, .commitmentBroken, .noSuchPairing, .notAnIPhone, .noSuchQuestion,
            .questionExpired, .questionChanged, .notOffered, .badToken:
            String(describing: self)
        }
    }
}

// How a request that ran ended.
public enum DeviceRequestEnd: Codable, Hashable, Sendable {
    // Kept with its Idempotency-Key.
    case answered(status: Int, DeviceAnswer?)
    // The contract's code. Not kept, so the same key can be tried again.
    case refused(code: String)
}

// A request and what came of it, by its device and Idempotency-Key, which outlive osmatesd for 24 hours.
public struct DeviceAttempt: Codable, Hashable, Sendable {
    public static let lifetime: TimeInterval = 24 * 60 * 60
    public static let perDevice = 1000

    public var device: RemoteDeviceID
    public var key: String
    public var fingerprint: Data
    public var startedAt: Date
    // The trail's line of the first request, which a repeat's names.
    public var line: UInt64?
    public var state: State

    public enum State: Codable, Hashable, Sendable {
        case underWay
        case answered(DeviceAnswer)
        // osmatesd or osmates-remoted ended before the answer: it may have been done or not.
        case unknown
    }

    public init(
        device: RemoteDeviceID, key: String, fingerprint: Data, startedAt: Date, line: UInt64? = nil,
        state: State = .underWay
    ) {
        self.device = device
        self.key = key
        self.fingerprint = fingerprint
        self.startedAt = startedAt
        self.line = line
        self.state = state
    }

    public func isOver(at now: Date) -> Bool { now >= startedAt + Self.lifetime }
}

// The nonces a person's confirmation signs: each for one device and one request, once, within 2 minutes.
public struct DeviceNonces: Sendable {
    static let lifetime: TimeInterval = 120
    static let perDevice = 16

    private struct Nonce {
        var text: String
        var device: RemoteDeviceID
        var request: Data
        var end: Date
    }

    // The oldest first.
    private var nonces: [Nonce] = []

    public init() {}

    public mutating func add(_ text: String, for device: RemoteDeviceID, about request: Data, at now: Date) {
        nonces.removeAll { $0.end <= now }
        if nonces.count(where: { $0.device == device }) >= Self.perDevice,
            let oldest = nonces.firstIndex(where: { $0.device == device })
        {
            nonces.remove(at: oldest)
        }
        nonces.append(Nonce(text: text, device: device, request: request, end: now + Self.lifetime))
    }

    // Spent whatever it was for, so one nonce gets one try.
    public mutating func take(_ text: String, by device: RemoteDeviceID, about request: Data, at now: Date) -> Bool {
        guard let index = nonces.firstIndex(where: { $0.text == text && $0.device == device }) else { return false }
        let nonce = nonces.remove(at: index)
        return nonce.request == request && now < nonce.end
    }

    public mutating func forget(_ device: RemoteDeviceID) { nonces.removeAll { $0.device == device } }
}
