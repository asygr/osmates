import Foundation
import OSMatesApplication
import OSMatesDomain
import OSMatesRemoteAPI
import OSMatesRemoteProtocol
import OpenAPIRuntime

typealias WebAuthnCredential = Components.Schemas.WebAuthnCredential

// A browser's passkey at the tailnet name: added from a link of this Mac, then what opens a session.
struct PasskeySignIn: Sendable {
    let site: TailnetName
    let macName: String
    let service: any RemotePasskeyHelperService
    let sessions: BrowserSessions

    private static let timeout = 120_000

    private var origin: String { TailnetListener.origin(site) }

    // MARK: - A new passkey

    // PublicKeyCredentialCreationOptionsJSON: ES256, kept on this device or in its password manager, the person verified.
    func creationOptions(for code: String) throws -> (ticket: String, publicKey: OpenAPIObjectContainer) {
        guard PasskeyInvite.isCode(code) else { throw Self.inviteInvalid }
        let challenge = sessions.challenge(for: code)
        let name = "OSMates on \(macName)"
        return (
            challenge.ticket,
            try OpenAPIObjectContainer(unvalidatedValue: [
                "rp": ["id": site.rawValue, "name": name],
                "user": ["id": Base64URL.encode(challenge.user), "name": name, "displayName": name],
                "challenge": Base64URL.encode(challenge.bytes),
                "pubKeyCredParams": [["type": "public-key", "alg": WebAuthn.es256] as [String: any Sendable]],
                "timeout": Self.timeout,
                "authenticatorSelection": [
                    "residentKey": "required", "requireResidentKey": true, "userVerification": "required",
                ] as [String: any Sendable],
                "attestation": "none",
            ])
        )
    }

    // Checked here against the challenge, then once more by osmatesd against the link it made.
    func add(
        _ credential: WebAuthnCredential, named name: String, code: String, ticket: String
    ) async throws -> RemoteDeviceID {
        guard PasskeyInvite.isCode(code) else { throw Self.inviteInvalid }
        guard let challenge = sessions.take(ticket, code: code) else { throw Self.ticketExpired }
        guard let id = credential.bytes, let publicKey = credential.part("publicKey"),
            let clientData = credential.part("clientDataJSON"),
            let authenticatorData = credential.part("authenticatorData")
        else { throw ProblemError(400, .passkeyInvalid, "The browser's answer isn't a passkey this Mac takes.") }
        let count: UInt32
        do {
            count = try WebAuthn.checkRegistration(
                clientData: clientData, authenticatorData: authenticatorData, publicKey: publicKey, credential: id,
                challenge: challenge, site: site, origin: origin)
        } catch {
            throw ProblemError(passkey: error)
        }
        let added: DeviceReference
        do {
            added = try await service.registerPasskey(
                PasskeyRegistration(
                    code: code, name: name, site: site, credential: id, publicKey: publicKey, signCount: count))
        } catch ServiceError.deviceNotAllowed {
            throw Self.inviteInvalid
        } catch ServiceError.invalidInput {
            throw ProblemError(409, .passkeyInvalid, "This Mac has this passkey already, or can't take its name.")
        }
        // osmatesd's next state carries it too. The session needs it now.
        sessions.admit(
            TailnetPasskey(
                Passkey(
                    id: added.id, name: added.name, site: site, credential: id, publicKey: publicKey,
                    signCount: count, addedAt: .now)))
        return added.id
    }

    // MARK: - Signing in

    // PublicKeyCredentialRequestOptionsJSON. It lists no credential: passkeys are found by their site, and a peer in the
    // tailnet learns none of their IDs.
    func requestOptions() throws -> (ticket: String, publicKey: OpenAPIObjectContainer) {
        let challenge = sessions.challenge()
        return (challenge.ticket, try Self.request(Base64URL.encode(challenge.bytes), at: site))
    }

    func signIn(_ credential: WebAuthnCredential, ticket: String) async throws -> RemoteDeviceID {
        guard let challenge = sessions.take(ticket) else { throw Self.ticketExpired }
        let assertion = try PasskeyAssertion(credential)
        guard let passkey = sessions.passkey(credential: assertion.credential) else {
            throw ProblemError(
                409, .passkeyInvalid, "This Mac doesn't know this passkey. Add one from Settings > Remote on the Mac.")
        }
        let count: UInt32
        do {
            count = try WebAuthn.checkAssertion(
                clientData: assertion.clientData, authenticatorData: assertion.authenticatorData,
                signature: assertion.signature, publicKey: passkey.publicKey, challenge: challenge, site: site,
                origin: origin, signCount: passkey.signCount)
        } catch {
            throw ProblemError(passkey: error)
        }
        do {
            _ = try await service.passkeySignedIn(passkey.id, signCount: count)
        } catch ServiceError.deviceNotAllowed {
            throw ProblemError(passkey: .countWentBack)
        }
        return passkey.id
    }

    // What the browser signs before one request runs.
    static func confirmation(_ asked: PasskeyChallenge) throws -> ProblemError {
        var problem = ProblemError(401, .confirmationRequired, "Confirm that it's you.")
        problem.confirmation = .init(
            ticket: asked.ticket,
            publicKey: .init(
                additionalProperties: try request(asked.ticket, at: asked.site, by: asked.credential)))
        return problem
    }

    private static func request(
        _ challenge: String, at site: TailnetName, by credential: Data? = nil
    ) throws -> OpenAPIObjectContainer {
        var options: [String: any Sendable] = [
            "challenge": challenge, "rpId": site.rawValue, "timeout": timeout, "userVerification": "required",
        ]
        if let credential {
            options["allowCredentials"] = [["type": "public-key", "id": Base64URL.encode(credential)]]
        }
        return try OpenAPIObjectContainer(unvalidatedValue: options)
    }

    static let inviteInvalid = ProblemError(
        409, .inviteInvalid, "This link was used, ran out or isn't this Mac's. Make a new one on the Mac.")
    static let ticketExpired = ProblemError(410, .ticketExpired, "That took too long. Try again.")
}

extension ProblemError {
    init(passkey problem: WebAuthn.Problem) {
        let title =
            switch problem {
            case .wrongOrigin, .crossOrigin, .wrongSite: "The passkey was made for another address."
            case .userNotVerified, .userNotPresent:
                "The passkey didn't check that it's you. Use Face ID, Touch ID or your device's passcode."
            case .notES256: "This Mac doesn't take this kind of passkey."
            case .countWentBack: "This passkey may have been copied. Remove it on the Mac, and add a new one."
            case .malformed, .wrongType, .wrongChallenge, .wrongCredential, .badSignature:
                "The passkey's answer didn't check out. Try again."
            }
        self.init(409, .passkeyInvalid, title)
    }
}

extension WebAuthnCredential {
    fileprivate var bytes: Data? {
        guard _type == "public-key", let bytes = Base64URL.decode(rawId), bytes.count <= Passkey.maximumCredential
        else { return nil }
        return bytes
    }

    fileprivate func part(_ name: String) -> Data? {
        (response.additionalProperties.value[name] as? String).flatMap(Base64URL.decode)
    }
}

extension PasskeyAssertion {
    init(_ credential: WebAuthnCredential) throws {
        guard let id = credential.bytes, let clientData = credential.part("clientDataJSON"),
            let authenticatorData = credential.part("authenticatorData"), let signature = credential.part("signature")
        else { throw ProblemError(400, .passkeyInvalid, "The browser's answer isn't a passkey's.") }
        self.init(
            credential: id, clientData: clientData, authenticatorData: authenticatorData, signature: signature)
    }
}
