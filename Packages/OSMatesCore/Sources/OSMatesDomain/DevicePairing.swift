import CryptoKit
import Foundation

// How a device asks: with the QR code, by comparing digits, or as one that is paired and replaces its keys.
public enum DevicePairingMethod: String, Codable, Hashable, Sendable, CaseIterable {
    case scan, compare, again
}

// What a device sends to pair (docs/remote-protocol.md section 4).
public struct DevicePairingRequest: Codable, Hashable, Sendable {
    public var method: DevicePairingMethod
    // Of the QR code, with `scan`.
    public var secret: Data?
    // SHA-256 of the device's nonce, with `compare`.
    public var commitment: Data?
    public var name: String
    public var kind: PairedDevice.Kind
    public var model: String?
    public var keys: PairedDeviceKeys

    public init(
        method: DevicePairingMethod, secret: Data? = nil, commitment: Data? = nil, name: String,
        kind: PairedDevice.Kind, model: String? = nil, keys: PairedDeviceKeys
    ) {
        self.method = method
        self.secret = secret
        self.commitment = commitment
        self.name = name
        self.kind = kind
        self.model = model
        self.keys = keys
    }
}

// Where a pairing stands, as the device reads it.
public struct DevicePairing: Codable, Hashable, Sendable {
    public enum State: String, Codable, Hashable, Sendable {
        // Waits for the nonce behind the commitment, then for the person at the Mac.
        case nonce, person, allowed, refused, expired

        public var isWaiting: Bool { self == .nonce || self == .person }
    }

    public var id: UUID
    public var state: State
    public var expiresAt: Date
    // Left out with `again`, which shows no digits.
    public var macNonce: Data?

    public init(id: UUID, state: State, expiresAt: Date, macNonce: Data?) {
        self.id = id
        self.state = state
        self.expiresAt = expiresAt
        self.macNonce = macNonce
    }
}

// The six digits both screens show, which no message holds. The contract's `PairingCode` works them out alike.
public enum DevicePairingDigits {
    private static let label = Data("osmates-pair-2".utf8)

    // `secret` is the device's nonce, or the QR code's secret.
    public static func make(mac: DeviceTLSKey, device: DeviceTLSKey, secret: Data, macNonce: Data) -> String {
        let digest = SHA256.hash(data: label + mac.spki + device.spki + secret + macNonce)
        let value = digest.prefix(8).reduce(UInt64(0)) { $0 << 8 | UInt64($1) } % 1_000_000
        let digits = String(value)
        return String(repeating: "0", count: 6 - digits.count) + digits
    }
}

// The Mac's side of pairing: the one window a person opened, who asks in it, and what the person said.
public struct DevicePairingDesk: Sendable {
    public enum Window: Hashable, Sendable {
        case scan(secret: Data)
        case compare

        public var method: DevicePairingMethod {
            switch self {
            case .scan: .scan
            case .compare: .compare
            }
        }

        var lifetime: TimeInterval {
            switch self {
            case .scan: 120
            case .compare: 300
            }
        }
    }

    public enum Problem: Error, Hashable, Sendable {
        case closed, secretWrong, busy, keyInUse, commitmentBroken, noSuchPairing, unreadable
        // Seconds until the Mac takes the next one, after a person's Don't Allow.
        case tooSoon(Int)
    }

    // Who asks, by the handshake.
    public struct Caller: Codable, Hashable, Sendable {
        public var key: DeviceTLSKey
        public var address: String

        public init(key: DeviceTLSKey, address: String) {
            self.key = key
            self.address = address
        }

        public func reference(named name: String) -> DeviceReference {
            DeviceReference(id: key.id, name: name, fingerprint: key.fingerprint)
        }
    }

    public struct Request: Sendable {
        public let id: UUID
        public let caller: Caller
        public let asked: DevicePairingRequest
        public fileprivate(set) var state: DevicePairing.State
        public let expiresAt: Date
        fileprivate let macNonce: Data
        // Once the secret or the nonce behind them is known.
        public fileprivate(set) var digits: String?

        func isOver(at now: Date) -> Bool { state.isWaiting && now >= expiresAt }

        public func pairing(at now: Date) -> DevicePairing {
            DevicePairing(
                id: id, state: isOver(at: now) ? .expired : state, expiresAt: expiresAt,
                macNonce: asked.method == .again ? nil : macNonce)
        }
    }

    public static let attempts = 5
    static let pairingLifetime: TimeInterval = 120
    static let refusalLifetime: TimeInterval = 600

    private var window: (kind: Window, end: Date)?
    public private(set) var attemptsLeft = 0
    // The last one asked, which its device may read until it expires.
    public private(set) var request: Request?
    // When a person last refused a paired device its new keys.
    private var refusals: [RemoteDeviceID: Date] = [:]

    public init() {}

    // MARK: - The person at the Mac

    // Takes the place of a window or a question that was open.
    public mutating func open(_ kind: Window, at now: Date) {
        window = (kind, (now + kind.lifetime).wholeSeconds)
        attemptsLeft = Self.attempts
        request = nil
    }

    // A question it brought ends with it, which its device may still read.
    public mutating func close() {
        window = nil
        if let request, request.state.isWaiting, request.asked.method != .again { self.request?.state = .expired }
    }

    public func window(at now: Date) -> (kind: Window, end: Date)? {
        window.flatMap { now < $0.end ? $0 : nil }
    }

    // What the Mac asks the person now.
    public func question(at now: Date) -> Request? {
        request.flatMap { $0.state == .person && !$0.isOver(at: now) ? $0 : nil }
    }

    // The request as it was asked, once the person answered it in time.
    public mutating func answer(_ id: UUID, allows: Bool, at now: Date) -> Request? {
        guard var request = question(at: now), request.id == id else { return nil }
        request.state = allows ? .allowed : .refused
        self.request = request
        if allows, request.asked.method != .again { window = nil }
        if !allows, request.asked.method == .again { refusals[request.caller.key.id] = now }
        return request
    }

    public mutating func forget(_ device: RemoteDeviceID) {
        refusals[device] = nil
        if request?.caller.key.id == device { request = nil }
    }

    // MARK: - The device

    // `macNonce` is made after the caller's key is known, so nobody can search for a key that gives the digits.
    public mutating func start(
        _ asked: DevicePairingRequest, by caller: Caller, mac: DeviceTLSKey, book: PairedDeviceBook, at now: Date,
        macNonce: Data
    ) throws(Problem) -> (pairing: DevicePairing, isNew: Bool) {
        if let request, request.caller.key == caller.key, request.asked == asked, now < request.expiresAt {
            return (request.pairing(at: now), false)
        }
        let window = window(at: now)?.kind
        try check(asked, by: caller.key.id, window: window, book: book, at: now)
        if let request, request.state.isWaiting, !request.isOver(at: now) { throw .busy }
        var request = Request(
            id: UUID(), caller: caller, asked: asked, state: asked.method == .compare ? .nonce : .person,
            expiresAt: (now + Self.pairingLifetime).wholeSeconds, macNonce: macNonce)
        switch window {
        case .scan(let secret) where asked.method == .scan:
            request.digits = DevicePairingDigits.make(
                mac: mac, device: caller.key, secret: secret, macNonce: macNonce)
            // Spent, whatever the person answers.
            self.window = nil
        case .compare where asked.method == .compare: attemptsLeft -= 1
        default: break
        }
        self.request = request
        return (request.pairing(at: now), true)
    }

    private func check(
        _ asked: DevicePairingRequest, by id: RemoteDeviceID, window: Window?, book: PairedDeviceBook, at now: Date
    ) throws(Problem) {
        switch asked.method {
        case .again:
            guard book.device(id) != nil else { throw .closed }
            if let wait = refusals[id].map({ $0.timeIntervalSince(now) + Self.refusalLifetime }), wait > 0 {
                throw .tooSoon(Int(wait.rounded(.up)))
            }
        case .scan:
            guard case .scan(let secret) = window else { throw .closed }
            guard let given = asked.secret, given.isSame(as: secret) else { throw .secretWrong }
        case .compare:
            guard case .compare = window, attemptsLeft > 0 else { throw .closed }
            guard asked.commitment != nil else { throw .unreadable }
        }
        guard asked.keys.areKeys else { throw .unreadable }
        guard !book.isTaken(asked.keys, by: id) else { throw .keyInUse }
    }

    // A nonce that isn't the one behind the commitment ends the pairing.
    public mutating func reveal(
        _ nonce: Data, of id: UUID, by key: DeviceTLSKey, mac: DeviceTLSKey, at now: Date
    ) throws(Problem) -> DevicePairing {
        var request = try own(id, by: key)
        guard request.state == .nonce, !request.isOver(at: now) else { return request.pairing(at: now) }
        guard Data(SHA256.hash(data: nonce)) == request.asked.commitment else {
            self.request = nil
            throw .commitmentBroken
        }
        request.digits = DevicePairingDigits.make(
            mac: mac, device: request.caller.key, secret: nonce, macNonce: request.macNonce)
        request.state = .person
        self.request = request
        return request.pairing(at: now)
    }

    public func own(_ id: UUID, by key: DeviceTLSKey) throws(Problem) -> Request {
        guard let request, request.id == id, request.caller.key == key else { throw .noSuchPairing }
        return request
    }

    public mutating func cancel(_ id: UUID, by key: DeviceTLSKey) -> Bool {
        guard let request, request.id == id, request.caller.key == key else { return false }
        self.request = nil
        return request.state.isWaiting
    }
}

extension Data {
    // Takes as long for a wrong first byte as for a wrong last one.
    func isSame(as other: Data) -> Bool {
        count == other.count && zip(self, other).reduce(UInt8(0)) { $0 | ($1.0 ^ $1.1) } == 0
    }
}
