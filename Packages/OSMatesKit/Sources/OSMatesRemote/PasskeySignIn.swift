import Foundation
import OSMatesApplication
import OSMatesDomain

// A browser's passkey at the tailnet name: added from a link of this Mac, then what opens a session (ADR-0174).
struct PasskeySignIn {
    let site: TailnetName
    let macName: String
    let service: any RemotePasskeyHelperService
    let sessions: WebSessions

    static let notALink = WebRefusal(400, "This link isn't one that adds a passkey.")
    static let notARegistration = WebRefusal(400, "The browser's answer isn't a passkey this Mac takes.")
    static let notAnAssertion = WebRefusal(400, "The browser's answer isn't a passkey's.")

    private var origin: String { TailnetListener.origin(site) }

    struct Link: Decodable {
        var code: String
    }

    // PublicKeyCredentialCreationOptions in their JSON form: ES256, a platform authenticator, the person verified.
    func creationOptions(for link: Link) async throws(WebRefusal) -> CreationOptions {
        guard PasskeyInvite.isCode(link.code) else { throw Self.notALink }
        let (ticket, challenge, user) = await sessions.challenge(for: link.code)
        return CreationOptions(
            ticket: ticket,
            publicKey: .init(
                rp: .init(id: site.rawValue, name: "OSMates on \(macName)"),
                user: .init(
                    id: Base64URL.encode(user ?? Data()), name: "OSMates on \(macName)",
                    displayName: "OSMates on \(macName)"),
                challenge: Base64URL.encode(challenge),
                pubKeyCredParams: [.init(type: "public-key", alg: WebAuthn.es256)],
                timeout: 120_000,
                authenticatorSelection: .init(
                    authenticatorAttachment: "platform", residentKey: "preferred", userVerification: "required"),
                attestation: "none"))
    }

    struct CreationOptions: Encodable {
        struct PublicKey: Encodable {
            struct RP: Encodable {
                var id: String
                var name: String
            }
            struct User: Encodable {
                var id: String
                var name: String
                var displayName: String
            }
            struct Parameter: Encodable {
                var type: String
                var alg: Int
            }
            struct Selection: Encodable {
                var authenticatorAttachment: String
                var residentKey: String
                var userVerification: String
            }
            var rp: RP
            var user: User
            var challenge: String
            var pubKeyCredParams: [Parameter]
            var timeout: Int
            var authenticatorSelection: Selection
            var attestation: String
        }
        var ticket: String
        var publicKey: PublicKey
    }

    struct Registration: Decodable {
        var ticket: String
        var code: String
        var name: String
        var credential: String
        var clientData: String
        var authenticatorData: String
        var publicKey: String
    }

    // Checked here against the challenge, then once more by osmatesd against the link it made. Returns the cookie of the
    // session the browser is signed in with.
    func add(_ request: Registration) async throws(WebRefusal) -> String {
        guard PasskeyInvite.isCode(request.code), let credential = Base64URL.decode(request.credential),
            let clientData = Base64URL.decode(request.clientData),
            let authenticatorData = Base64URL.decode(request.authenticatorData),
            let publicKey = Base64URL.decode(request.publicKey)
        else { throw Self.notARegistration }
        guard let challenge = await sessions.take(request.ticket, code: request.code) else {
            throw WebRefusal(409, "The request to add a passkey has expired. Open the link again.")
        }
        let count: UInt32
        do {
            count = try WebAuthn.checkRegistration(
                clientData: clientData, authenticatorData: authenticatorData, publicKey: publicKey,
                credential: credential, challenge: challenge, site: site, origin: origin)
        } catch {
            throw WebRefusal(400, Self.reason(error))
        }
        do {
            let added = try await service.registerPasskey(
                PasskeyRegistration(
                    code: request.code, name: request.name, site: site, credential: credential, publicKey: publicKey,
                    signCount: count))
            // osmatesd's next state carries it too; the session needs it now.
            await sessions.admit(
                TailnetPasskey(
                    Passkey(
                        id: added.id, name: added.name, site: site, credential: credential, publicKey: publicKey,
                        signCount: count, addedAt: .now)))
            return await sessions.open(added.id)
        } catch {
            throw WebRefusal(403, WebRefusal.message(error))
        }
    }

    // No credential is listed: the passkeys are discoverable, and a tailnet peer learns none of their ids.
    func requestOptions() async -> RequestOptions {
        let (ticket, challenge, _) = await sessions.challenge()
        return RequestOptions(
            ticket: ticket,
            publicKey: .init(
                challenge: Base64URL.encode(challenge), rpId: site.rawValue, timeout: 120_000,
                userVerification: "required"))
    }

    struct RequestOptions: Encodable {
        struct PublicKey: Encodable {
            var challenge: String
            var rpId: String
            var timeout: Int
            var userVerification: String
        }
        var ticket: String
        var publicKey: PublicKey
    }

    struct Assertion: Decodable {
        var ticket: String
        var credential: String
        var clientData: String
        var authenticatorData: String
        var signature: String
    }

    // Returns the new session's cookie.
    func signIn(_ request: Assertion) async throws(WebRefusal) -> String {
        guard let credential = Base64URL.decode(request.credential),
            let clientData = Base64URL.decode(request.clientData),
            let authenticatorData = Base64URL.decode(request.authenticatorData),
            let signature = Base64URL.decode(request.signature)
        else { throw Self.notAnAssertion }
        guard let challenge = await sessions.take(request.ticket) else {
            throw WebRefusal(409, "The sign-in has expired. Try again.")
        }
        guard let passkey = await sessions.passkey(credential: credential) else {
            throw WebRefusal(403, "This passkey isn't one this Mac knows. Add it from Settings > Remote.")
        }
        let count: UInt32
        do {
            count = try WebAuthn.checkAssertion(
                clientData: clientData, authenticatorData: authenticatorData, signature: signature,
                publicKey: passkey.publicKey, challenge: challenge, site: site, origin: origin,
                signCount: passkey.signCount)
        } catch {
            throw WebRefusal(403, Self.reason(error))
        }
        do {
            _ = try await service.passkeySignedIn(passkey.id, signCount: count)
        } catch {
            throw WebRefusal(403, WebRefusal.message(error))
        }
        return await sessions.open(passkey.id)
    }

    static func reason(_ error: any Error) -> String {
        switch error as? WebAuthn.Problem {
        case .wrongOrigin?, .crossOrigin?, .wrongSite?: "The passkey was made for another address."
        case .userNotVerified?, .userNotPresent?: "The passkey didn't verify you. Use Face ID, Touch ID or your code."
        case .notES256?: "This passkey's kind isn't one this Mac takes."
        case .countWentBack?: "This passkey's counter went back. Remove it and add it again."
        default: "The passkey's answer didn't check out. Try again."
        }
    }
}
