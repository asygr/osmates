import Foundation
import OSMatesDomain

// A browser at the tailnet name as a caller: a passkey and the session the helper opened for it. RemoteSessions keeps
// the passkeys, so nothing here needs the devices' own listener (ADR-0278).
extension DeviceAccess {
    func start() {
        try? store.removeOldAttempts(at: now())
    }

    // Every passkey that may be used now, told without a wait, so that a removal holds from the next request on.
    nonisolated func passkeys(are list: [Passkey]) {
        let next = Dictionary(list.map { ($0.id, $0) }) { first, _ in first }
        let gone = passkeys.withLock { passkeys in
            defer { passkeys = next }
            return passkeys.keys.filter { next[$0] == nil }
        }
        guard !gone.isEmpty else { return }
        Task { for id in gone { await forget(id) } }
    }

    nonisolated func passkey(_ id: RemoteDeviceID) -> Passkey? { passkeys.withLock { $0[id] } }

    // The helper went, and every page's session with it.
    func helperEnded() async {
        await stopped()
        confirmations = BrowserConfirmations()
        await dropCallers(where: \.isPasskey)
    }

    func confirmation(
        _ request: DeviceRequest, _ fingerprint: Data, from passkey: Passkey
    ) async -> DeviceAdmission? {
        guard let session = request.session else { return .refused(.notPaired) }
        guard !confirmations.spend(fingerprint, passkey: passkey.id, session: session, at: now()) else { return nil }
        let ticket = Base64URL.encode(Self.random())
        confirmations.ask(ticket, passkey: passkey.id, session: session, about: fingerprint, at: now())
        return .confirmWithPasskey(
            PasskeyChallenge(ticket: ticket, site: passkey.site, credential: passkey.credential))
    }

    // Allows the one request the ticket is about, which the browser then sends again.
    func confirm(
        _ assertion: PasskeyAssertion, ticket: String, by id: RemoteDeviceID, session: UUID
    ) async throws {
        guard let request = confirmations.take(ticket, passkey: id, session: session, at: now()),
            let challenge = Base64URL.decode(ticket)
        else { throw DeviceRefusalReason.ticketExpired }
        guard let passkey = passkey(id) else { throw DeviceRefusalReason.notPaired }
        guard assertion.credential == passkey.credential else {
            throw DeviceRefusalReason.passkeyInvalid(.wrongCredential)
        }
        let count: UInt32
        do {
            count = try WebAuthn.checkAssertion(
                clientData: assertion.clientData, authenticatorData: assertion.authenticatorData,
                signature: assertion.signature, publicKey: passkey.publicKey, challenge: challenge,
                site: passkey.site, origin: TailnetListener.origin(passkey.site), signCount: passkey.signCount)
        } catch {
            throw DeviceRefusalReason.passkeyInvalid(error)
        }
        do {
            try await passkeySigned(id, count: count)
        } catch {
            throw DeviceRefusalReason.passkeyInvalid(.countWentBack)
        }
        guard isPaired(id) else { throw DeviceRefusalReason.notPaired }
        confirmations.confirm(request, passkey: id, session: session, at: now())
    }

    // MARK: - Answers

    func answerQuestion(
        _ id: String, with decision: RemoteDecision, digest: String, run: UUID
    ) async throws -> RemoteQuestionEntry {
        guard let request = running[run], !request.isSpent, request.device.id.isPasskey,
            request.operation == (request.isConfirmed ? "confirmAnswer" : "answerQuestion")
        else { throw DeviceRefusalReason.notAdmitted }
        running[run]?.isSpent = true
        let answered = try await take(by: request.isConfirmed ? .confirmed : .answer) {
            try self.ledger.judge(
                decision, digest: digest, to: id, from: request.device, isConfirmed: request.isConfirmed,
                now: self.now())
        }
        return try await question(answered, for: request.device.id)
    }
}
