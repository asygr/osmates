import CryptoKit
import Foundation
import OSMatesRemoteAPI
import OSMatesRemoteProtocol
import Synchronization

// The Mac's side of pairing: the one window a person opened, who asks in it, and the devices it knows.
public final class PairingDesk: Sendable {
    typealias Schemas = Components.Schemas

    public enum Window: Sendable {
        case scan(secret: Data)
        case compare

        var lifetime: TimeInterval {
            switch self {
            case .scan: 120
            case .compare: 300
            }
        }
    }

    public struct Question: Sendable {
        public var deviceName: String
        // Nil for `again`, which has none.
        public var digits: String?
    }

    struct Device: Sendable {
        var name: String
        var kind: Schemas.DeviceKind
        var pairedAt: Date
        // What signs its answers now. `again` changes these and nothing else.
        var keys: Schemas.DeviceKeys
        // The iPhone that added this Watch.
        var owner: String?
    }

    private struct Request {
        var id: String
        var caller: String
        var tlsKey: P256.Signing.PublicKey
        var asked: Schemas.PairingRequest
        var state: Schemas.Pairing.StatePayload.Value1Payload
        var end: Date
        var macNonce: Data
        var digits: String?
        var answeredAt: Date?

        var isWaiting: Bool { [.nonce, .person].contains(state) }
        func isOver(at now: Date) -> Bool { isWaiting && now >= end }
    }

    private struct State {
        var window: (kind: Window, end: Date)?
        var attempts = 0
        var request: Request?
        var devices: [String: Device] = [:]
        var removed: Set<String> = []
        // When a person last refused a device its new keys.
        var refusals: [String: Date] = [:]
        var waiters: [UUID: AsyncStream<Void>.Continuation] = [:]

        func window(at now: Date) -> Window? { window.flatMap { now < $0.end ? $0.kind : nil } }
    }

    static let attempts = 5
    static let pairingLifetime: TimeInterval = 120
    static let refusalLifetime: TimeInterval = 600

    public let tlsKey = P256.Signing.PrivateKey()
    let signingKey = P256.Signing.PrivateKey()
    let sealingKey = P256.KeyAgreement.PrivateKey()
    private let name: String
    private let now: @Sendable () -> Date
    private let state = Mutex(State())

    init(name: String, now: @escaping @Sendable () -> Date) {
        self.name = name
        self.now = now
    }

    // MARK: - The person at the Mac

    public func open(_ window: Window) {
        let end = now() + window.lifetime
        change { state in
            state.window = (window, end)
            state.attempts = 0
            state.request = nil
        }
    }

    // What the Mac asks. Nil while there is nothing to ask.
    public var question: Question? {
        let now = now()
        return state.withLock { state in
            guard let request = state.request, request.state == .person, !request.isOver(at: now) else { return nil }
            return Question(deviceName: request.asked.device.name, digits: request.digits)
        }
    }

    public func answer(allows: Bool) {
        let now = now()
        change { state in
            guard var request = state.request, request.state == .person, !request.isOver(at: now) else { return }
            request.state = allows ? .allowed : .refused
            request.answeredAt = now
            state.request = request
            guard allows else {
                if request.asked.method == .again { state.refusals[request.caller] = now }
                return
            }
            if request.asked.method == .again {
                state.devices[request.caller]?.keys = request.asked.keys
            } else {
                state.devices[request.caller] = Device(
                    name: request.asked.device.name, kind: request.asked.device.kind, pairedAt: now,
                    keys: request.asked.keys)
                state.removed.remove(request.caller)
                state.window = nil
            }
        }
    }

    // With the Watches it added.
    public func remove(_ device: String) {
        change { state in
            for id in state.devices.filter({ $0.key == device || $0.value.owner == device }).keys {
                state.devices[id] = nil
                state.removed.insert(id)
                state.refusals[id] = nil
            }
        }
    }

    // MARK: - Callers

    // In the handshake: a removed device gets in to be told, and a stranger only while a person waits for one or until
    // its own pairing ends, to read a refusal.
    public func admits(_ key: P256.Signing.PublicKey) -> Bool {
        let now = now()
        return state.withLock { state in
            let id = key.thumbprint
            return state.devices[id] != nil || state.removed.contains(id) || state.window(at: now) != nil
                || state.request.map { $0.caller == id && now < $0.end } == true
        }
    }

    // The device's ID is the thumbprint of its TLS key.
    public func isPaired(_ id: String) -> Bool { device(id) != nil }

    // `.anyone` for a key the Mac doesn't know.
    public func callerKind(of id: String) -> OperationRule.Caller {
        device(id).map { $0.owner == nil ? .device : .watch } ?? .anyone
    }

    // What a paired device signs its confirmations with.
    public func confirmationKey(of id: String) -> P256.Signing.PublicKey? { device(id)?.keys.confirmation?.signingKey }

    func device(_ id: String) -> Device? { state.withLock { $0.devices[id] } }

    // Whose answer a token's `kid` is.
    func signer(_ keyID: String) -> String? {
        state.withLock { state in state.devices.first { $0.value.keys.thumbprints.contains(keyID) }?.key }
    }

    // Paired without a window, for the demo and for tests that begin after the pairing.
    public func pair(
        _ id: String, name: String, kind: Components.Schemas.DeviceKind, keys: Components.Schemas.DeviceKeys
    ) {
        let now = now()
        change { $0.devices[id] = Device(name: name, kind: kind, pairedAt: now, keys: keys) }
    }

    func addWatch(_ asked: Schemas.WatchRequest, to owner: String) throws -> Schemas.Device {
        guard let id = asked.tlsKey.signingKey?.thumbprint, asked.answerKey.signingKey != nil,
            asked.sealingKey.agreementKey != nil
        else { throw ProblemError(400, .invalidRequest, "One of the keys isn't one.") }
        let now = now()
        return try change { state in
            guard state.devices[owner]?.kind.known == .iPhone else {
                throw ProblemError(409, .notAnIPhone, "Only an iPhone adds an Apple Watch.")
            }
            let keys = Schemas.DeviceKeys(answer: asked.answerKey, sealing: asked.sealingKey)
            let others = state.devices.filter { $0.key != id }.values.flatMap(\.keys.thumbprints)
            guard state.devices[id].map({ $0.owner == owner }) ?? true,
                Set(others).isDisjoint(with: keys.thumbprints)
            else { throw ProblemError(409, .keyInUse, "Another device has one of these keys.") }
            state.devices[id] = Device(
                name: asked.name, kind: .init(.appleWatch), pairedAt: now, keys: keys, owner: owner)
            state.removed.remove(id)
            return .init(
                id: id, name: asked.name, kind: .init(.appleWatch), pairedAt: now, canConfirm: false, watches: [])
        }
    }

    func removeWatch(_ id: String, of owner: String) {
        guard device(id)?.owner == owner else { return }
        remove(id)
    }

    func listing(_ id: String) throws -> Schemas.Device {
        try state.withLock { state in
            guard let device = state.devices[id] else {
                throw ProblemError(401, .deviceNotPaired, "This Mac isn't paired with the device.")
            }
            let watches = state.devices.filter { $0.value.owner == id }
                .map { Schemas.PairedWatch(id: $0.key, name: $0.value.name, pairedAt: $0.value.pairedAt) }
            return .init(
                id: id, name: device.name, kind: device.kind, pairedAt: device.pairedAt,
                canConfirm: device.keys.confirmation != nil, watches: watches.sorted { $0.pairedAt < $1.pairedAt })
        }
    }

    // What a device keeps of the Mac.
    public var identity: Components.Schemas.PairedMac {
        .init(
            id: signingKey.publicKey.thumbprint, name: name, signingKey: .init(signingKey.publicKey),
            sealingKey: .init(sealingKey.publicKey))
    }

    var waiterCount: Int { state.withLock { $0.waiters.count } }

    func start(_ asked: Schemas.PairingRequest, by caller: Caller) throws -> Schemas.Pairing {
        guard let tlsKey = caller.tlsKey else { throw ProblemError(400, .invalidRequest, "No certificate.") }
        let now = now()
        return try change { state in
            if let request = state.request, request.caller == caller.id, request.asked == asked, now < request.end {
                return answer(request, at: now)
            }
            let window = state.window(at: now)
            try Self.check(asked, by: caller, in: state, window: window, at: now)
            if let request = state.request, request.isWaiting, !request.isOver(at: now) {
                throw ProblemError(409, .pairingBusy, "Another device is asking.")
            }
            var request = Request(
                id: UUID().uuidString, caller: caller.id, tlsKey: tlsKey, asked: asked,
                state: asked.method == .compare ? .nonce : .person, end: now + Self.pairingLifetime,
                macNonce: .random(32))
            if asked.method == .compare { state.attempts += 1 }
            if asked.method == .scan, case .scan(let secret) = window {
                request.digits = digits(request, secret: secret)
                // Spent, whatever the person answers.
                state.window = nil
            }
            state.request = request
            return answer(request, at: now)
        }
    }

    private static func check(
        _ asked: Schemas.PairingRequest, by caller: Caller, in state: State, window: Window?, at now: Date
    ) throws {
        let closed = ProblemError(409, .pairingClosed, "Open Settings > Remote > Add on the Mac first.")
        switch asked.method {
        case .again:
            guard state.devices[caller.id] != nil else { throw closed }
            if let wait = state.refusals[caller.id].map({ $0.timeIntervalSince(now) + refusalLifetime }), wait > 0 {
                throw ProblemError(
                    429, .tooManyRequests, "The person at the Mac said no.",
                    fields: [(.retryAfter, String(Int(wait.rounded(.up))))])
            }
        case .scan:
            guard case .scan(let secret) = window else { throw closed }
            guard let given = asked.secret.flatMap({ Data(base64URL: $0) }), isSame(given, secret) else {
                throw ProblemError(409, .pairingSecretWrong, "This code is for another pairing.")
            }
        case .compare:
            guard case .compare = window, state.attempts < attempts else { throw closed }
            guard asked.commitment != nil else {
                throw ProblemError(400, .invalidRequest, "The request has no commitment.")
            }
        }
        let signing = [asked.keys.answer, asked.keys.confirmation].compactMap { $0 }
        guard signing.allSatisfy({ $0.signingKey != nil }), asked.keys.sealing.map({ $0.agreementKey != nil }) != false
        else {
            throw ProblemError(400, .invalidRequest, "One of the keys isn't one.")
        }
        let others = state.devices.filter { $0.key != caller.id }.values.flatMap(\.keys.thumbprints)
        guard Set(others).isDisjoint(with: asked.keys.thumbprints) else {
            throw ProblemError(409, .keyInUse, "Another device has one of these keys.")
        }
    }

    func reveal(_ nonce: String, of id: String, by caller: Caller) throws -> Schemas.Pairing {
        let now = now()
        return try change { state in
            var request = try Self.request(id, by: caller, in: state)
            guard request.state == .nonce, !request.isOver(at: now) else { return answer(request, at: now) }
            guard let data = Data(base64URL: nonce), PairingCode.commitment(to: data) == request.asked.commitment else {
                state.request = nil
                throw ProblemError(409, .commitmentBroken, "The pairing was changed on the way.")
            }
            request.digits = digits(request, secret: data)
            request.state = .person
            state.request = request
            return answer(request, at: now)
        }
    }

    // Once its state changes or the wait ends.
    func pairing(_ id: String, by caller: Caller, wait: Duration) async throws -> Schemas.Pairing {
        let waiter = UUID()
        let (changes, change) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
        state.withLock { $0.waiters[waiter] = change }
        defer { state.withLock { _ = $0.waiters.removeValue(forKey: waiter) } }

        @Sendable func read() throws -> Schemas.Pairing {
            let now = now()
            return try state.withLock { answer(try Self.request(id, by: caller, in: $0), at: now) }
        }
        let first = try read()
        guard wait > .zero, [.nonce, .person].contains(first.state.known) else { return first }
        await withTaskGroup { group in
            group.addTask {
                for await _ in changes where (try? read().state) != first.state { return }
            }
            group.addTask { try? await Task.sleep(for: wait) }
            await group.next()
            group.cancelAll()
        }
        return try read()
    }

    func cancel(_ id: String, by caller: Caller) {
        change { state in
            if let request = state.request, request.id == id, request.caller == caller.id { state.request = nil }
        }
    }

    // MARK: -

    private func change<Result>(_ body: (inout State) throws -> Result) rethrows -> Result {
        try state.withLock { state in
            defer { for waiter in state.waiters.values { waiter.yield() } }
            return try body(&state)
        }
    }

    private static func request(_ id: String, by caller: Caller, in state: State) throws -> Request {
        guard let request = state.request, request.id == id, request.caller == caller.id else {
            throw ProblemError(404, .noSuchPairing, "This pairing is over.")
        }
        return request
    }

    private func digits(_ request: Request, secret: Data) -> String {
        PairingCode.digits(
            macKeyDER: tlsKey.publicKey.derRepresentation, deviceKeyDER: request.tlsKey.derRepresentation,
            deviceSecret: secret, macNonce: request.macNonce)
    }

    private func answer(_ request: Request, at now: Date) -> Schemas.Pairing {
        var pairing = Schemas.Pairing(
            id: request.id, state: .init(request.isOver(at: now) ? .expired : request.state), expiresAt: request.end,
            macNonce: request.asked.method == .again ? nil : request.macNonce.base64URL)
        if request.state == .allowed, let answeredAt = request.answeredAt {
            pairing.mac = identity
            pairing.device = .init(
                id: request.caller, name: request.asked.device.name, kind: request.asked.device.kind,
                pairedAt: answeredAt,
                canConfirm: request.asked.keys.confirmation != nil, watches: [])
        }
        return pairing
    }

    // Takes as long for a wrong first byte as for a wrong last one.
    private static func isSame(_ one: Data, _ other: Data) -> Bool {
        one.count == other.count && zip(one, other).reduce(UInt8(0)) { $0 | ($1.0 ^ $1.1) } == 0
    }
}

extension Components.Schemas.DeviceKeys {
    // Of the keys that sign.
    var thumbprints: [String] { [answer, confirmation].compactMap { $0?.signingKey?.thumbprint } }
}
