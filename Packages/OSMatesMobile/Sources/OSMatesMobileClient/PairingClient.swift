import CryptoKit
import Foundation
import OSMatesMobileApplication
import OSMatesMobileDevice
import OSMatesMobileDomain
import OSMatesRemoteAPI
import OSMatesRemoteProtocol

public struct PairingClient: PairingService {
    private let keys: any DeviceKeys
    private let agent: UserAgent
    private let wait: Int

    public init(keys: any DeviceKeys, agent: UserAgent) {
        self.init(keys: keys, agent: agent, wait: RemotePairing.wait)
    }

    init(keys: any DeviceKeys, agent: UserAgent, wait: Int) {
        self.keys = keys
        self.agent = agent
        self.wait = wait
    }

    public func code(in text: String) throws(PairingFailure) -> ScannedCode {
        guard let url = URL(string: text) else { throw .notAPairingCode }
        let link: PairingLink
        do {
            link = try PairingLink(url)
        } catch {
            switch error {
            case .notAPairingCode: throw .notAPairingCode
            case .laterVersion: throw .mac(.appTooOld)
            }
        }
        return ScannedCode(
            name: link.name, pin: KeyPin(sha256: link.tlsKeyHash), secret: link.secret,
            addresses: link.addresses.compactMap(MacAddress.init))
    }

    public func ask(
        _ target: PairingTarget, as device: DeviceDescription, isFirst: Bool
    ) async throws(PairingFailure) -> any PairingConversation {
        let set: DeviceKeySet
        do { set = try await keys.forPairing(isFirst: isFirst) } catch { throw .mac(.keys(error)) }
        let (addresses, pin) =
            switch target {
            case .code(let code): (code.addresses, KeyPin?.some(code.pin))
            case .address(let address): ([address], nil)
            case .again(let mac): (mac.addresses, KeyPin?.some(mac.pin))
            }
        let winner: MacRace.Winner
        do {
            winner = try await MacRace(identity: set.tls, agent: agent).first(of: addresses, pin: pin)
        } catch {
            throw .mac(error)
        }
        do {
            return try await RemotePairing.begin(
                target, addresses: addresses, device: device, keys: set, wait: wait, on: winner)
        } catch {
            winner.session.close()
            throw error
        }
    }
}

struct RemotePairing: PairingConversation {
    // Seconds the Mac holds the question open. Its answer has to arrive before `PinnedSession.idleTimeout`.
    static let wait = 20
    static let pause = Duration.seconds(1)

    let digits: String
    private let id: String
    private let expiresAt: Date
    private let wait: Int
    private let pin: KeyPin
    private let addresses: [MacAddress]
    private let winner: MacRace.Winner
    private let deviceID: String

    // `winner.session` keeps the Mac's key from here on, so every step is with the same Mac.
    static func begin(
        _ target: PairingTarget, addresses: [MacAddress], device: DeviceDescription, keys: DeviceKeySet, wait: Int,
        on winner: MacRace.Winner
    ) async throws(PairingFailure) -> RemotePairing {
        let client = winner.client
        var request = Schemas.PairingRequest(
            method: .scan, device: .init(device),
            keys: .init(
                answer: .init(keys.answer), sealing: keys.sealing.map { .init($0) },
                confirmation: keys.confirmation.map { .init($0) }))
        let secret: Data
        switch target {
        case .code(let code):
            secret = code.secret
            request.secret = secret.base64URL
        case .address:
            // CryptoKit's keys come from the system's random numbers.
            secret = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
            request.method = .compare
            request.commitment = PairingCode.commitment(to: secret)
        case .again:
            secret = Data()
            request.method = .again
        }
        var pairing = try await call(on: winner) { [request] in
            try await client.startPairing(body: .json(request)).created.body.json
        }
        if pairing.state.known == .nonce {
            pairing = try await call(on: winner) { [id = pairing.id] in
                try await client.revealPairingNonce(
                    path: .init(pairingId: id), body: .json(.init(nonce: secret.base64URL))
                ).ok.body.json
            }
        }
        guard let macKey = winner.session.macKey else { throw .mac(.unreachable) }
        if case .again = target {
            return RemotePairing(
                digits: "", id: pairing.id, expiresAt: pairing.expiresAt, wait: wait, pin: KeyPin(macKey),
                addresses: addresses, winner: winner, deviceID: keys.tls.publicKey.thumbprint)
        }
        guard let nonce = pairing.macNonce.flatMap({ Data(base64URL: $0) }),
            nonce.count == 32
        else { throw .mac(.unreachable) }
        return RemotePairing(
            digits: PairingCode.digits(
                macKeyDER: macKey.derRepresentation, deviceKeyDER: keys.tls.publicKey.derRepresentation,
                deviceSecret: secret, macNonce: nonce),
            id: pairing.id, expiresAt: pairing.expiresAt, wait: wait, pin: KeyPin(macKey), addresses: addresses,
            winner: winner, deviceID: keys.tls.publicKey.thumbprint)
    }

    func allowed() async throws(PairingFailure) -> PairedMac {
        while true {
            let pairing: Schemas.Pairing
            do {
                pairing = try await Self.call(on: winner) {
                    try await winner.client.getPairing(path: .init(pairingId: id), query: .init(wait: wait))
                        .ok.body.json
                }
            } catch {
                // The app was away for a moment, or the network was. The Mac still asks until the time is up.
                guard error.isPassing, Date.now < expiresAt, (try? await Task.sleep(for: Self.pause)) != nil else {
                    throw error
                }
                continue
            }
            switch pairing.state.known {
            case .allowed:
                guard
                    let mac = pairing.mac.flatMap({ PairedMac($0, deviceID: deviceID, pin: pin, addresses: addresses) })
                else {
                    throw .mac(.unreachable)
                }
                return mac
            case .refused: throw .refused
            case .expired: throw .expired
            case .nonce, .person, nil:
                guard !Task.isCancelled else { throw .expired }
            }
        }
    }

    func cancel() async {
        try? await Self.call(on: winner) {
            _ = try await winner.client.cancelPairing(path: .init(pairingId: id)).noContent
        }
    }

    func close() { winner.session.close() }

    private static func call<Output>(
        on winner: MacRace.Winner, _ body: () async throws -> Output
    ) async throws(PairingFailure) -> Output {
        do {
            return try await RemoteFailure.catching(body)
        } catch {
            guard case .refused(let problem, _) = error else { throw .mac(MacFailure(error, on: winner.session)) }
            switch problem.code.known {
            case .pairingClosed: throw .closed
            // Something in between changed the pairing.
            case .commitmentBroken: throw .otherDigits
            case .pairingSecretWrong: throw .codeOutOfDate
            case .pairingBusy, .tooManyRequests: throw .busy
            case .noSuchPairing: throw .expired
            default: throw .mac(MacFailure(error, on: winner.session))
            }
        }
    }
}

extension PairingFailure {
    fileprivate var isPassing: Bool {
        switch self {
        case .mac(.noNetwork), .mac(.unreachable), .mac(.endedAfterKey): true
        default: false
        }
    }
}
