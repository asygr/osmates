import Foundation

// The answer of a passkey to a challenge, as WebAuthn's `get()` gave it, its parts still unchecked.
public struct PasskeyAssertion: Codable, Hashable, Sendable {
    public var credential: Data
    public var clientData: Data
    public var authenticatorData: Data
    public var signature: Data

    public init(credential: Data, clientData: Data, authenticatorData: Data, signature: Data) {
        self.credential = credential
        self.clientData = clientData
        self.authenticatorData = authenticatorData
        self.signature = signature
    }
}

// What a browser is asked to sign before one request of its session runs. The ticket is the challenge in base64url.
public struct PasskeyChallenge: Codable, Hashable, Sendable {
    public var ticket: String
    public var site: TailnetName
    public var credential: Data

    public init(ticket: String, site: TailnetName, credential: Data) {
        self.ticket = ticket
        self.site = site
        self.credential = credential
    }
}

// The requests a browser's person confirms with the passkey: each for one session and one request, once, within
// 2 minutes from the ask and 2 more from the confirmation.
public struct BrowserConfirmations: Sendable {
    static let lifetime: TimeInterval = 120
    static let perSession = 16

    private struct Asked {
        var ticket: String
        var passkey: RemoteDeviceID
        var session: UUID
        var request: Data
        var end: Date
        var isConfirmed = false
    }

    // The oldest first.
    private var asked: [Asked] = []

    public init() {}

    public mutating func ask(
        _ ticket: String, passkey: RemoteDeviceID, session: UUID, about request: Data, at now: Date
    ) {
        asked.removeAll { $0.end <= now }
        if asked.count(where: { $0.session == session }) >= Self.perSession,
            let oldest = asked.firstIndex(where: { $0.session == session })
        {
            asked.remove(at: oldest)
        }
        asked.append(
            Asked(ticket: ticket, passkey: passkey, session: session, request: request, end: now + Self.lifetime))
    }

    // Gives the request the ticket is about. A ticket gets one try, whatever comes of it.
    public mutating func take(
        _ ticket: String, passkey: RemoteDeviceID, session: UUID, at now: Date
    ) -> Data? {
        guard
            let index = asked.firstIndex(where: {
                $0.ticket == ticket && $0.passkey == passkey && $0.session == session && !$0.isConfirmed
            })
        else { return nil }
        let one = asked.remove(at: index)
        return now < one.end ? one.request : nil
    }

    public mutating func confirm(_ request: Data, passkey: RemoteDeviceID, session: UUID, at now: Date) {
        asked.append(
            Asked(
                ticket: "", passkey: passkey, session: session, request: request, end: now + Self.lifetime,
                isConfirmed: true))
    }

    public mutating func spend(_ request: Data, passkey: RemoteDeviceID, session: UUID, at now: Date) -> Bool {
        guard
            let index = asked.firstIndex(where: {
                $0.isConfirmed && $0.request == request && $0.passkey == passkey && $0.session == session
            })
        else { return false }
        return now < asked.remove(at: index).end
    }

    public mutating func forget(_ passkey: RemoteDeviceID) { asked.removeAll { $0.passkey == passkey } }

    public mutating func end(_ session: UUID) { asked.removeAll { $0.session == session } }
}
