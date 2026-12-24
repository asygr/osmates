import CryptoKit
import Foundation
import Testing

@testable import OSMatesDomain

// A device with its keys, as it answers a question it was sent.
struct AnsweringDevice {
    let answer = P256.Signing.PrivateKey()
    let confirmation = P256.Signing.PrivateKey()
    let sealing = P256.KeyAgreement.PrivateKey()
    let tls = DeviceTLSKey(P256.Signing.PrivateKey().publicKey)

    func paired(_ kind: PairedDevice.Kind = .iPhone, name: String = "Phone") -> PairedDevice {
        PairedDevice(
            id: tls.id, name: name, kind: kind, fingerprint: tls.fingerprint,
            keys: PairedDeviceKeys(
                answer: JWK(answer.publicKey), sealing: JWK(sealing.publicKey),
                confirmation: JWK(confirmation.publicKey)), pairedAt: RemoteQuestionTests.asked)
    }

    func claims(_ entry: RemoteQuestionEntry, _ decision: RemoteDecision, to mac: MacRemoteKeys) -> AnswerClaims {
        AnswerClaims(
            iss: tls.id.rawValue, aud: mac.macID, jti: UUID().uuidString, iat: 1, question: entry.question.id,
            digest: entry.digest, decision: decision)
    }

    func seal(_ claims: some Encodable, confirmed: Bool = false, to mac: MacRemoteKeys) throws -> String {
        let token = try CompactJWS.sign(
            QuestionToken.payload(claims), type: QuestionToken.answer, with: confirmed ? confirmation : answer)
        return try CompactJWE.seal(token, to: mac.sealing.publicKey)
    }

    func answer(
        _ entry: RemoteQuestionEntry, _ decision: RemoteDecision, confirmed: Bool = false, to mac: MacRemoteKeys
    ) throws -> String {
        try seal(claims(entry, decision, to: mac), confirmed: confirmed, to: mac)
    }
}

@Suite struct QuestionLedgerTests {
    let mac = MacRemoteKeys(
        signing: P256.Signing.PrivateKey(), sealing: P256.KeyAgreement.PrivateKey(),
        requests: SymmetricKey(size: .bits256))
    let phone = AnsweringDevice()
    let tablet = AnsweringDevice()
    let start = RemoteQuestionTests.asked
    var ledger = QuestionLedger()
    var request = ApprovalRequest(
        sequence: 1, client: RemoteQuestionTests.agent, subject: RemoteQuestionTests.use,
        createdAt: RemoteQuestionTests.asked)

    init() { ledger.follow([AskedQuestion(request)], at: 1, now: start) }

    var devices: [PairedDevice] { [phone.paired(), tablet.paired(.iPad, name: "Tablet")] }

    mutating func entry(for device: AnsweringDevice, _ id: String? = nil) throws -> RemoteQuestionEntry {
        try #require(try ledger.entry(id ?? request.id.rawValue, for: device.tls.id, signedBy: mac.signing))
    }

    func judge(
        _ token: String, _ way: RemoteAnswerWay = .answer, from caller: AnsweringDevice?, after: TimeInterval = 1
    ) throws -> QuestionLedger.Verdict {
        try ledger.judge(
            token, by: way, from: caller?.tls.id, devices: devices, keys: mac, now: start.addingTimeInterval(after))
    }

    mutating func close(_ closing: ApprovalClosing) {
        request.close(closing)
        ledger.follow([AskedQuestion(request)], at: 2, now: start.addingTimeInterval(1))
    }

    @Test mutating func aDeviceGetsItsOwnTokenOnce() throws {
        let first = try entry(for: phone)
        let token = try #require(first.token)
        #expect(try entry(for: phone) == first && first.digest == QuestionToken.digest(of: token))
        let other = try entry(for: tablet)
        #expect(other.token != first.token && other.question == first.question)
        let claims = try QuestionToken.claims(
            QuestionClaims.self,
            from: CompactJWS.verify(token, type: QuestionToken.question, by: mac.signing.publicKey))
        #expect(claims.question == first.question && claims.aud == phone.tls.id.rawValue && claims.iss == mac.macID)
        #expect(claims.exp - claims.iat == Int64(RemoteQuestion.lifetime))
    }

    @Test mutating func theQuickAllowAndANoNeedNoConfirmation() throws {
        let entry = try entry(for: phone)
        for decision in [RemoteDecision(isAllowed: true, duration: .session), .deny] {
            guard case .take(let answer) = try judge(phone.answer(entry, decision, to: mac), from: phone) else {
                Issue.record("not taken")
                return
            }
            #expect(answer.decision == decision && !answer.isConfirmed && answer.device.name == "Phone")
        }
    }

    // Every kind for every length, by the network, iCloud and a browser: only the tap ADR-0282 names is taken.
    @Test func anyOtherAllowNeedsTheConfirmationKey() throws {
        let passkey = DeviceReference(id: .passkey(), name: "Laptop", fingerprint: DeviceFingerprint(spki: Data([1])))
        for subject in try RemoteQuestionTests.subjects() {
            let request = ApprovalRequest(
                sequence: 1, client: RemoteQuestionTests.agent, subject: subject, createdAt: start)
            var ledger = QuestionLedger()
            ledger.follow([AskedQuestion(request)], at: 1, now: start)
            let id = request.id.rawValue
            let entry = try #require(try ledger.entry(id, for: phone.tls.id, signedBy: mac.signing))
            let shown = try #require(try ledger.entry(id, for: passkey.id, signedBy: mac.signing))
            for duration in GrantDuration.allCases {
                let allow = RemoteDecision(isAllowed: true, duration: duration)
                func verdict(_ way: RemoteAnswerWay, confirmed: Bool) throws -> QuestionLedger.Verdict {
                    try ledger.judge(
                        phone.answer(entry, allow, confirmed: confirmed, to: mac), by: way,
                        from: way == .cloud ? nil : phone.tls.id, devices: devices, keys: mac, now: start)
                }
                let isQuick = subject == RemoteQuestionTests.use && duration == .session
                for way in [RemoteAnswerWay.answer, .cloud] {
                    let taken = try? verdict(way, confirmed: false)
                    #expect((taken != nil) == isQuick, "\(subject) for \(duration) by \(way)")
                }
                let confirmed = try? verdict(.confirmed, confirmed: true)
                #expect((confirmed != nil) == request.durations.contains(duration), "\(subject) for \(duration)")
                #expect(throws: QuestionLedger.Refusal.notOffered, "a browser, \(subject) for \(duration)") {
                    try ledger.judge(
                        allow, digest: shown.digest, to: id, from: passkey, isConfirmed: false, now: start)
                }
            }
        }
    }

    @Test mutating func eachWayTakesItsOwnKey() throws {
        let entry = try entry(for: phone)
        let quick = RemoteDecision(isAllowed: true, duration: .session)
        #expect(throws: QuestionLedger.Refusal.badToken) {
            try judge(phone.answer(entry, quick, to: mac), .confirmed, from: phone)
        }
        #expect(throws: QuestionLedger.Refusal.badToken) {
            try judge(phone.answer(entry, quick, confirmed: true, to: mac), .answer, from: phone)
        }
    }

    @Test mutating func aTokenIsItsDevicesAndThisMacs() throws {
        let entry = try entry(for: phone)
        let good = phone.claims(entry, .deny, to: mac)
        #expect(throws: QuestionLedger.Refusal.badToken) { try judge(phone.seal(good, to: mac), from: tablet) }
        var (issuer, audience) = (good, good)
        issuer.iss = tablet.tls.id.rawValue
        audience.aud = "another"
        for claims in [issuer, audience] {
            #expect(throws: QuestionLedger.Refusal.badToken) { try judge(phone.seal(claims, to: mac), from: phone) }
        }
        let stranger = AnsweringDevice()
        #expect(throws: QuestionLedger.Refusal.badToken) {
            try judge(stranger.answer(entry, .deny, to: mac), .cloud, from: nil)
        }
        // Another Mac's answer, left in the same iCloud.
        let other = MacRemoteKeys(
            signing: P256.Signing.PrivateKey(), sealing: P256.KeyAgreement.PrivateKey(), requests: mac.requests)
        #expect(throws: QuestionLedger.Refusal.badToken) {
            try judge(phone.answer(entry, .deny, to: other), .cloud, from: nil)
        }
        #expect(throws: QuestionLedger.Refusal.badToken) { try judge("no token", from: phone) }
    }

    @Test mutating func anAnswerWithMoreInItIsRefused() throws {
        let entry = try entry(for: phone)
        let claims = try JSONSerialization.jsonObject(
            with: QuestionToken.encode(phone.claims(entry, .deny, to: mac)))
        var more = try #require(claims as? [String: Any])
        more["onlyThis"] = true
        let payload = try JSONSerialization.data(withJSONObject: more)
        let token = try CompactJWS.sign(payload, type: QuestionToken.answer, with: phone.answer)
        #expect(throws: QuestionLedger.Refusal.badToken) {
            try judge(CompactJWE.seal(token, to: mac.sealing.publicKey), from: phone)
        }
    }

    @Test mutating func anAnswerIsToTheWordsTheDeviceGot() throws {
        let old = try entry(for: phone)
        let answer = try phone.answer(old, .deny, to: mac)
        request.close(ApprovalClosing(reason: .replaced, at: start))
        let next = ApprovalRequest(
            sequence: 2, client: request.client, subject: RemoteQuestionTests.sharing, createdAt: start)
        ledger.follow([AskedQuestion(request), AskedQuestion(next)], at: 2, now: start.addingTimeInterval(1))
        #expect(
            throws: QuestionLedger.Refusal.closed(try #require(ledger.closing(of: old.question.id, for: phone.tls.id)))
        ) { try judge(answer, from: phone) }
        #expect(try entry(for: phone).closing?.reason == .replaced)
        let new = try entry(for: phone, next.id.rawValue)
        #expect(new.question.risk == .confirm && new.closing == nil)
        // The new question's name over the old one's words.
        var moved = phone.claims(old, .deny, to: mac)
        moved.question = next.id.rawValue
        #expect(throws: QuestionLedger.Refusal.changed) { try judge(phone.seal(moved, to: mac), from: phone) }
        let ids = try ledger.list(for: phone.tls.id, signedBy: mac.signing).map(\.question.id)
        #expect(ids == [next.id.rawValue, old.question.id])
    }

    @Test mutating func theFirstAnswerWinsAndCountsAgain() throws {
        let mine = try phone.answer(entry(for: phone), .deny, to: mac)
        let theirs = try tablet.answer(entry(for: tablet), .deny, to: mac)
        guard case .take(let taken) = try judge(mine, from: phone) else { return }
        close(
            ApprovalClosing(
                reason: .denied, at: start, by: phone.paired().reference, decision: .deny, digest: taken.digest))
        #expect(try judge(mine, from: phone) == .taken(request.id.rawValue))
        #expect(try judge(mine, .cloud, from: nil) == .taken(request.id.rawValue))
        let closing = RemoteClosing(reason: .denied, at: start, by: "Phone", isByCaller: false, decision: .deny)
        #expect(throws: QuestionLedger.Refusal.closed(closing)) { try judge(theirs, from: tablet) }
        // The same person's other word comes late too.
        #expect(throws: QuestionLedger.Refusal.self) {
            try judge(phone.answer(entry(for: phone), .deny, to: mac), from: phone)
        }
        #expect(try entry(for: phone).closing?.isByCaller == true)
    }

    @Test mutating func thisMacsClockEndsAQuestion() throws {
        let entry = try entry(for: phone)
        let answer = try phone.answer(entry, .deny, to: mac)
        #expect(throws: QuestionLedger.Refusal.expired) {
            try judge(answer, from: phone, after: RemoteQuestion.lifetime)
        }
        close(ApprovalClosing(reason: .expired, at: start))
        #expect(throws: QuestionLedger.Refusal.expired) { try judge(answer, from: phone) }
    }

    @Test mutating func aRemovedDevicesTokensCountNoMore() throws {
        let answer = try phone.answer(entry(for: phone), .deny, to: mac)
        ledger.forget(phone.tls.id)
        #expect(throws: QuestionLedger.Refusal.changed) { try judge(answer, from: phone) }
    }

    @Test mutating func aClosedQuestionIsKeptForAWhile() throws {
        close(ApprovalClosing(reason: .withdrawn, at: start))
        ledger.follow([], at: 3, now: start.addingTimeInterval(2 * RemoteQuestion.lifetime - 1))
        #expect(ledger.entries.count == 1)
        ledger.follow([], at: 1, now: start.addingTimeInterval(3 * RemoteQuestion.lifetime))
        #expect(ledger.entries.count == 1, "older news changes nothing")
        ledger.follow([], at: 4, now: start.addingTimeInterval(2 * RemoteQuestion.lifetime))
        #expect(ledger.entries.isEmpty)
    }

    // MARK: - iCloud

    @Test mutating func aCopyOpensForEachDeviceAndNoOther() throws {
        let copies = try ledger.copies(for: devices, signedBy: mac.signing)
        let copy = try #require(copies.first)
        #expect(copies.count == 1 && copy.kind == .question && copy.name == request.id.rawValue)
        let tokens = try copy.sealed().tokens
        let entry = try entry(for: tablet)
        let mine = try #require(
            tokens.first { (try? CompactJWE.keyID(of: $0)) == JWK(tablet.sealing.publicKey).thumbprint })
        #expect(try CompactJWE.open(mine, with: tablet.sealing) == entry.token, "the same token by both ways")
        #expect(!tokens.joined().contains("claude"))
        #expect(throws: JOSE.Problem.self) { try CompactJWE.open(mine, with: phone.sealing) }
        #expect(try CloudEnvelope(data: copy.sealed().data()).tokens.count == 2)
    }

    @Test mutating func aClosingSaysWhoAndHow() throws {
        close(ApprovalClosing(reason: .allowed, at: start, by: phone.paired().reference))
        let copy = try #require(try ledger.copies(for: devices, signedBy: mac.signing).first)
        #expect(copy.kind == .closing && copy.name == "closing-\(request.id)")
        #expect(try ledger.copies(for: devices, signedBy: mac.signing) == [copy], "signed once")
        for (device, isCaller) in [(phone, true), (tablet, false)] {
            let reader = try #require(copy.readers.first { $0.key == JWK(device.sealing.publicKey) })
            let claims = try QuestionToken.claims(
                ClosingClaims.self,
                from: CompactJWS.verify(reader.token, type: QuestionToken.closing, by: mac.signing.publicKey))
            #expect(claims.jti == request.id.rawValue && claims.aud == device.tls.id.rawValue)
            #expect(claims.closing.by == "Phone" && claims.closing.isByCaller == isCaller)
        }
    }

    @Test(arguments: ["", "{}", "[1]", #"["a""#]) func aRecordThatIsNoListIsRefused(_ text: String) {
        #expect(throws: JOSE.Problem.self) { try CloudEnvelope(data: Data(text.utf8)) }
    }

    // A browser signs nothing: its answer names the digest of the words it was shown.
    @Test mutating func aBrowsersAnswerIsForTheWordsItWasShown() throws {
        let passkey = DeviceReference(id: .passkey(), name: "Laptop", fingerprint: DeviceFingerprint(spki: Data([1])))
        let id = request.id.rawValue
        let entry = try #require(try ledger.entry(id, for: passkey.id, signedBy: mac.signing))
        #expect(entry.token == nil && !entry.digest.isEmpty)
        let allow = RemoteDecision(isAllowed: true, duration: .session)
        func judge(_ decision: RemoteDecision, _ digest: String, _ isConfirmed: Bool) throws -> QuestionLedger.Verdict {
            try ledger.judge(decision, digest: digest, to: id, from: passkey, isConfirmed: isConfirmed, now: start)
        }
        #expect(throws: QuestionLedger.Refusal.changed) { try judge(.deny, "other words", false) }
        #expect(throws: QuestionLedger.Refusal.notOffered) { try judge(allow, entry.digest, false) }
        for (decision, isConfirmed) in [(RemoteDecision.deny, false), (allow, true)] {
            guard case .take(let answer) = try judge(decision, entry.digest, isConfirmed) else {
                Issue.record("not taken")
                continue
            }
            #expect(answer.device == passkey && answer.decision == decision && answer.isConfirmed == isConfirmed)
        }
    }
}

@Suite struct BrowserConfirmationsTests {
    let start = Date(timeIntervalSince1970: 1_800_000_000)
    let passkey = RemoteDeviceID.passkey()
    let session = UUID()
    let request = Data("force-stop".utf8)
    var asked = BrowserConfirmations()

    init() { asked.ask("t", passkey: passkey, session: session, about: request, at: start) }

    mutating func take(_ ticket: String, passkey: RemoteDeviceID? = nil, session: UUID? = nil, after: TimeInterval = 0)
        -> Data?
    {
        asked.take(ticket, passkey: passkey ?? self.passkey, session: session ?? self.session, at: start + after)
    }

    mutating func spend(_ request: Data, session: UUID? = nil, after: TimeInterval = 0) -> Bool {
        asked.spend(request, passkey: passkey, session: session ?? self.session, at: start + after)
    }

    mutating func confirm() { asked.confirm(request, passkey: passkey, session: session, at: start) }

    @Test mutating func aTicketIsItsSessionsAndGoodOnce() {
        let taken = [
            take("t", session: UUID()), take("t", passkey: .passkey()), take("other"), take("t"), take("t"),
        ]
        #expect(taken == [nil, nil, nil, request, nil])
    }

    @Test mutating func aConfirmationIsForOneRequestOnce() {
        let unconfirmed = spend(request)
        #expect(!unconfirmed)
        confirm()
        let spent = [spend(Data("delete".utf8)), spend(request, session: UUID()), spend(request), spend(request)]
        #expect(spent == [false, false, true, false])
    }

    @Test mutating func bothEndAfter2MinutesWithTheSessionAndWithThePasskey() {
        let late = take("t", after: 120)
        #expect(late == nil)
        confirm()
        let lateSpent = spend(request, after: 120)
        confirm()
        asked.end(session)
        let afterTheSession = spend(request)
        confirm()
        asked.forget(passkey)
        let afterThePasskey = spend(request)
        #expect(!lateSpent && !afterTheSession && !afterThePasskey)
    }

    @Test mutating func aSessionHas16AtOnce() {
        for number in 0..<16 { asked.ask("t\(number)", passkey: passkey, session: session, about: request, at: start) }
        let taken = [take("t"), take("t0"), take("t15")]
        #expect(taken == [nil, request, request])
    }
}
