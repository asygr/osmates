import CryptoKit
import Foundation
import OSMatesDomain
import OSMatesRemoteAPI
import OSMatesRemoteProtocol

// Everything wrong in a body, since the generated code checks its form and none of the document's lengths.
struct FieldCheck {
    private(set) var errors: [Components.Schemas.FieldError] = []

    mutating func fails(_ pointer: String, _ detail: String) {
        errors.append(.init(pointer: pointer, detail: detail))
    }

    mutating func name(_ text: String, _ pointer: String) {
        if !DeviceName.isSayable(text) { fails(pointer, "1 to 64 printable characters.") }
    }

    mutating func nonce(_ text: String?, _ pointer: String) -> Data? {
        guard let data = text.flatMap({ Data(base64URL: $0) }), data.count == 32 else {
            fails(pointer, "32 bytes in base64url.")
            return nil
        }
        return data
    }

    mutating func signingKey(_ key: Components.Schemas.PublicKey, _ pointer: String) -> P256.Signing.PublicKey? {
        if key.signingKey == nil { fails(pointer, "No point of P-256.") }
        return key.signingKey
    }

    mutating func agreementKey(
        _ key: Components.Schemas.PublicKey, _ pointer: String
    ) -> P256.KeyAgreement.PublicKey? {
        if key.agreementKey == nil { fails(pointer, "No point of P-256.") }
        return key.agreementKey
    }

    func finish() throws {
        guard errors.isEmpty else {
            throw ProblemError(400, .invalidRequest, "The request has something wrong in it.", errors: errors)
        }
    }
}

extension DevicePairingRequest {
    init(_ body: Components.Schemas.PairingRequest) throws {
        var check = FieldCheck()
        var (secret, commitment): (Data?, Data?)
        switch body.method {
        case .scan: secret = check.nonce(body.secret, "/secret")
        case .compare: commitment = check.nonce(body.commitment, "/commitment")
        case .again: break
        }
        check.name(body.device.name, "/device/name")
        if let model = body.device.model { check.name(model, "/device/model") }
        // Its iPhone adds an Apple Watch.
        let kind = body.device.kind.known.flatMap { PairedDevice.Kind(rawValue: $0.rawValue) }
        if kind == nil || kind == .appleWatch { check.fails("/device/kind", "iPhone, iPad or mac.") }
        let answer = check.signingKey(body.keys.answer, "/keys/answer")
        let sealing = body.keys.sealing.flatMap { check.agreementKey($0, "/keys/sealing") }
        let confirmation = body.keys.confirmation.flatMap { check.signingKey($0, "/keys/confirmation") }
        try check.finish()
        guard let answer, let kind, let method = DevicePairingMethod(rawValue: body.method.rawValue) else {
            throw ProblemError(.unreadable)
        }
        self.init(
            method: method, secret: secret, commitment: commitment, name: body.device.name, kind: kind,
            model: body.device.model,
            keys: PairedDeviceKeys(
                answer: JWK(answer), sealing: sealing.map { JWK($0) }, confirmation: confirmation.map { JWK($0) }))
    }
}

extension DeviceWatchRequest {
    init(_ body: Components.Schemas.WatchRequest) throws {
        var check = FieldCheck()
        check.name(body.name, "/name")
        if let model = body.model { check.name(model, "/model") }
        let tls = check.signingKey(body.tlsKey, "/tlsKey")
        let answer = check.signingKey(body.answerKey, "/answerKey")
        let sealing = check.agreementKey(body.sealingKey, "/sealingKey")
        try check.finish()
        guard let tls, let answer, let sealing else { throw ProblemError(.unreadable) }
        self.init(
            name: body.name, model: body.model, tlsKey: DeviceTLSKey(tls),
            keys: PairedDeviceKeys(answer: JWK(answer), sealing: JWK(sealing)))
    }
}

extension Components.Schemas.PublicKey {
    init(_ key: JWK) { self.init(kty: .ec, crv: .p256, x: key.x, y: key.y) }
}

extension Components.Schemas.Pairing {
    init(_ pairing: DevicePairing, _ paired: DevicePaired?) {
        self.init(
            id: pairing.id.uuidString, state: .init(text: pairing.state.rawValue), expiresAt: pairing.expiresAt,
            macNonce: pairing.macNonce?.base64URL,
            mac: paired.map {
                .init(
                    id: $0.macID, name: $0.macName, signingKey: .init($0.signingKey), sealingKey: .init($0.sealingKey))
            }, device: paired.map { .init($0.device) })
    }
}

extension Components.Schemas.Device {
    init(_ listing: DeviceListing) {
        let device = listing.device
        self.init(
            id: device.id.rawValue, name: device.name, kind: .init(text: device.kind.rawValue),
            pairedAt: device.pairedAt, canConfirm: device.keys.confirmation != nil, appVersion: device.appVersion,
            systemVersion: device.systemVersion,
            watches: listing.watches.map { .init(id: $0.id.rawValue, name: $0.name, pairedAt: $0.pairedAt) })
    }
}

extension Components.Schemas.Mac {
    init(_ mac: MacDescription) {
        self.init(
            id: mac.id, name: mac.name, model: mac.host.model.isEmpty ? nil : mac.host.model,
            macOSVersion: mac.host.macOSVersion, appVersion: mac.host.appVersion,
            // None of the operations behind one is here yet.
            capabilities: [],
            addresses: mac.addresses.map {
                .init(host: $0.host, port: $0.port, kind: .init(text: $0.kind.rawValue))
            },
            limits: .init(
                cpuCount: mac.host.cpuCount, memoryBytes: .init(mac.host.memorySize),
                runningMacOSMachines: mac.host.runningMacOSMachines, viewsPerMachine: mac.host.viewsPerMachine),
            volumes: mac.host.volumes.map {
                .init(id: $0.id, name: $0.name, isAttached: $0.isAttached, isDefault: $0.isStartup)
            })
    }
}

// osmatesd signs its own types' JSON, so what stands beside a token is read from the same.
extension Components.Schemas.QuestionEntry {
    init(_ entry: RemoteQuestionEntry) throws { self = try Self.reading(entry) }
}

extension Components.Schemas.Closing {
    init(_ closing: RemoteClosing) throws { self = try Self.reading(closing) }
}

extension Decodable {
    fileprivate static func reading(_ value: some Encodable) throws -> Self {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(Self.self, from: QuestionToken.encode(value))
    }
}

extension Components.Schemas.Notifications {
    init(_ state: DeviceNotifications) {
        let title: String? =
            switch state {
            case .off, .on: nil
            case .noAccount: "Sign in to iCloud on this device first."
            case .noSealingKey: "Pair this device again, so that questions can be sealed for it."
            case .macUnavailable: "This Mac can't reach iCloud."
            case .macSignedOut: "Sign in to iCloud on the Mac first."
            case .otherAccount: "The Mac is signed in to another Apple Account."
            case .dataDeleted:
                "OSMates’ data in iCloud was deleted. Turn notifications off and on again on this device."
            }
        self.init(
            questions: state == .on,
            problem: title.map { ProblemError(409, .notificationsUnavailable, $0).problem })
    }
}
