import CryptoKit
import Foundation
import OSMatesExpectations
import OSMatesTesting
import Testing

@testable import OSMatesApplication
@testable import OSMatesDomain

// Agents' questions between AgentAccess, which asks and takes the first answer, and a person's devices.
struct QuestionWorld: Sendable {
    struct Device: Sendable {
        let answer = P256.Signing.PrivateKey()
        let confirmation = P256.Signing.PrivateKey()
        let sealing = P256.KeyAgreement.PrivateKey()
        let tls = DeviceTLSKey(P256.Signing.PrivateKey().publicKey)
        var id: RemoteDeviceID { tls.id }

        func paired(_ name: String, cloudAccount: String? = "account") -> PairedDevice {
            var device = PairedDevice(
                id: tls.id, name: name, kind: .iPhone, fingerprint: tls.fingerprint,
                keys: PairedDeviceKeys(
                    answer: JWK(answer.publicKey), sealing: JWK(sealing.publicKey),
                    confirmation: JWK(confirmation.publicKey)), pairedAt: Date(timeIntervalSince1970: 0))
            device.cloudAccount = cloudAccount
            return device
        }

        func seal(
            _ decision: RemoteDecision, to entry: RemoteQuestionEntry, confirmed: Bool = false, for mac: MacRemoteKeys
        ) throws -> String {
            let claims = AnswerClaims(
                iss: id.rawValue, aud: mac.macID, jti: UUID().uuidString, iat: 0, question: entry.question.id,
                digest: entry.digest, decision: decision)
            let token = try CompactJWS.sign(
                QuestionToken.payload(claims), type: QuestionToken.answer, with: confirmed ? confirmation : answer)
            return try CompactJWE.seal(token, to: mac.sealing.publicKey)
        }
    }

    let agents = AgentWorld()
    let store: FakePairedDeviceStore
    let keys = FakeMacRemoteKeyStore()
    let audit = FakeAuditRecorder()
    let access: DeviceAccess
    let phone = Device()
    let tablet = Device()

    init() {
        store = FakePairedDeviceStore(
            PairedDeviceBook(devices: [phone.paired("Phone"), tablet.paired("Tablet")]))
        let clock = agents.clock
        access = DeviceAccess(
            store: store, keys: keys, audit: audit, surroundings: .studio, timing: .init(poll: .milliseconds(2)),
            now: { clock.now }, agents: agents.access)
    }

    func serve() async throws {
        await access.turned(on: true)
        _ = try await access.answer(
            .serving(DeviceListenerReport(key: .init(P256.Signing.PrivateKey().publicKey), port: 7341)))
    }

    // An agent asks to use the machine, and what it asked with. Sessions of one program would share the question.
    func ask(
        ofAnother: Bool = false
    ) async throws -> (session: AgentSession, dev: MachineFacts, question: ApprovalRequest) {
        let session =
            if ofAnother {
                try await agents.session(501, client: AgentWorld.codex, clientProcess: 301, reportedName: "Codex")
            } else { try await agents.session() }
        let dev =
            if let known = try? await agents.supervisor.facts(of: "dev") { known } else {
                try await agents.facts(agents.machine())
            }
        return (session, dev, try await agents.asked(.observe(dev), by: session))
    }

    func entry(for device: Device, _ id: String) async throws -> RemoteQuestionEntry {
        guard case .question(let entry) = try await access.answer(.question(id, for: device.id)) else {
            throw TestFailure(description: "no question \(id)")
        }
        return entry
    }

    func send(
        _ token: String, to question: String, from device: Device, confirmed: Bool = false
    ) async throws -> DeviceReply {
        let operation = confirmed ? "confirmAnswer" : "answerQuestion"
        let request = DeviceRequest(
            device: device.id, address: "192.168.1.30", operation: operation, method: "POST",
            target: "/v1/questions/\(question)/answer", isAudited: true)
        guard case .admission(.run(let run)) = try await access.answer(.begin(request)) else {
            throw TestFailure(description: "not admitted")
        }
        let reply = try await access.answer(
            .answer(token, to: question, way: confirmed ? .confirmed : .answer, run: run))
        _ = try await access.answer(.end(run, .answered(status: 200, nil)))
        return reply
    }

    // What the trail has of answers a device's token gave.
    var answers: [AuditCall] { audit.calls.map(\.call).filter { $0.op == "answerApproval" } }
}

@Suite(.timeLimit(.minutes(1))) struct DeviceQuestionsTests {
    let world = QuestionWorld()
    var mac: MacRemoteKeys { world.keys.keys }

    @Test func aPhonesQuickAllowLetsTheAgentGoOn() async throws {
        try await world.serve()
        let (session, dev, question) = try await world.ask()
        let entry = try await world.entry(for: world.phone, question.id.rawValue)
        let quick = RemoteDecision(isAllowed: true, duration: try #require(entry.question.quickAllow))
        let token = try world.phone.seal(quick, to: entry, for: mac)
        guard case .question(let closed) = try await world.send(token, to: entry.question.id, from: world.phone) else {
            Issue.record("not answered")
            return
        }
        #expect(closed.closing?.reason == .allowed && closed.closing?.isByCaller == true)
        #expect(closed.closing?.decision == quick && closed.closing?.by == "Phone")
        try await world.agents.call(.observe(dev), by: session)
        let line = try #require(world.answers.first)
        #expect(world.answers.count == 1 && line.mustBeWritten && line.detail["way"] == AuditValue("api"))
        #expect(line.detail["confirmed"] == AuditValue(false))

        // Sent again, by iCloud too, it is the same answer.
        guard case .question = try await world.send(token, to: entry.question.id, from: world.phone) else {
            Issue.record("the same answer was refused")
            return
        }
        #expect(try await world.access.answerFromCloud(token) && world.answers.count == 1)
    }

    @Test func oneAnswerWinsAndTheOthersLearnWhose() async throws {
        try await world.serve()
        let (_, _, question) = try await world.ask()
        let mine = try await world.entry(for: world.phone, question.id.rawValue)
        let theirs = try await world.entry(for: world.tablet, question.id.rawValue)
        _ = try await world.send(
            world.phone.seal(.deny, to: mine, for: mac), to: mine.question.id, from: world.phone)
        let late = try await world.send(
            world.tablet.seal(.deny, to: theirs, for: mac), to: theirs.question.id, from: world.tablet)
        guard case .refused(.questionClosed(let closing)) = late else {
            Issue.record("\(late)")
            return
        }
        #expect(closing.reason == .denied && closing.by == "Phone" && closing.isByCaller == false)
        await #expect(throws: ServiceError.invalidInput("Question \(question.id) is denied already on \"Phone\".")) {
            try await world.agents.access.answer(question.id, with: .deny)
        }
        #expect(world.answers.count == 1)
    }

    @Test func theMacsOwnAnswerReachesTheDevices() async throws {
        try await world.serve()
        let (_, _, question) = try await world.ask()
        let entry = try await world.entry(for: world.phone, question.id.rawValue)
        try await world.agents.access.answer(question.id, with: .allow(.session))
        let closed = try await world.entry(for: world.phone, question.id.rawValue)
        #expect(closed.token == entry.token && closed.closing?.by == nil && closed.closing?.isByCaller == nil)
        #expect(closed.closing?.decision == RemoteDecision(isAllowed: true, duration: .session))
    }

    @Test func manyAnswersAtOnceCountOnce() async throws {
        try await world.serve()
        let (_, _, question) = try await world.ask()
        let id = question.id.rawValue
        var tokens: [(String, QuestionWorld.Device)] = []
        for device in [world.phone, world.tablet, world.phone, world.tablet] {
            let entry = try await world.entry(for: device, id)
            tokens.append((try device.seal(.deny, to: entry, for: mac), device))
        }
        let taken = try await withThrowingTaskGroup(of: Bool.self) { group in
            for (token, device) in tokens {
                group.addTask {
                    if case .question = try await world.send(token, to: id, from: device) { true } else { false }
                }
            }
            return try await group.reduce(into: 0) { $0 += $1 ? 1 : 0 }
        }
        #expect(taken == 1)
    }

    // The machine shares a folder since, so a tap for the old question allows nothing.
    @Test func whatChangedIsAskedAnew() async throws {
        try await world.serve()
        let (session, dev, question) = try await world.ask()
        let old = try await world.entry(for: world.phone, question.id.rawValue)
        let tap = try world.phone.seal(RemoteDecision(isAllowed: true, duration: .session), to: old, for: mac)
        var sharing = dev
        sharing.shares = [SharedFolder(name: "work", folder: URL(filePath: "/Users/me/work"), readOnly: true)]
        let again = try await world.agents.asked(.observe(sharing), by: session)
        guard
            case .refused(.questionClosed(let closing)) = try await world.send(
                tap, to: old.question.id, from: world.phone)
        else {
            Issue.record("an Allow of less than was asked")
            return
        }
        let next = try await world.entry(for: world.phone, again.id.rawValue)
        #expect(closing.reason == .replaced && next.question.machine?.shares.count == 1)
        #expect(next.question.quickAllow == nil && next.closing == nil)
    }

    // A browser at the tailnet name, which needs no listener of the devices.
    @Test func aBrowsersAnswerCountsForItsPasskeyAndItsRequest() async throws {
        let key = P256.Signing.PrivateKey()
        let site = try #require(TailnetName("studio.tail1234.ts.net"))
        let passkey = Passkey(
            name: "Laptop", site: site, credential: Data(count: 16), publicKey: key.publicKey.derRepresentation,
            addedAt: .now)
        let browser = UUID()
        world.access.passkeys(are: [passkey])
        let (session, dev, question) = try await world.ask()
        guard
            case .question(let entry) = try await world.access.answer(.question(question.id.rawValue, for: passkey.id))
        else {
            Issue.record("no question")
            return
        }
        let allow = RemoteDecision(isAllowed: true, duration: .session)
        #expect(entry.token == nil)
        func begin(_ operation: String) async throws -> UUID {
            let request = DeviceRequest(
                device: passkey.id, session: browser, address: "100.64.0.9", operation: operation, method: "POST",
                target: "/v1/questions/\(entry.question.id)/answer",
                needsConfirmation: operation == "confirmAnswer", isAudited: true)
            var admission = try await world.access.answer(.begin(request))
            if case .admission(.confirmWithPasskey(let asked)) = admission {
                let origin = TailnetListener.origin(site)
                let client = Data(
                    #"{"type":"webauthn.get","challenge":"\#(asked.ticket)","origin":"\#(origin)"}"#.utf8)
                let data = site.rpIDHash + [0x05] + Data(count: 4)
                let assertion = PasskeyAssertion(
                    credential: passkey.credential, clientData: client, authenticatorData: data,
                    signature: try key.signature(for: data + Data(SHA256.hash(data: client))).derRepresentation)
                let signed = DeviceCall.confirm(assertion, ticket: asked.ticket, by: passkey.id, session: browser)
                #expect(try await world.access.answer(signed) == .done)
                admission = try await world.access.answer(.begin(request))
            }
            guard case .admission(.run(let run)) = admission else {
                throw TestFailure(description: "not admitted")
            }
            return run
        }
        func answer(_ run: UUID) async throws -> DeviceReply {
            try await world.access.answer(.browserAnswer(allow, digest: entry.digest, to: entry.question.id, run: run))
        }
        let elsewhere = try await answer(begin("pauseMachine"))
        guard case .refused(.notAdmitted) = elsewhere else {
            Issue.record("\(elsewhere)")
            return
        }
        #expect(try await answer(begin("answerQuestion")) == .refused(.notOffered), "without the passkey")
        guard case .question(let closed) = try await answer(begin("confirmAnswer")) else {
            Issue.record("not answered")
            return
        }
        #expect(closed.closing?.reason == .allowed && closed.closing?.isByCaller == true)
        try await world.agents.call(.observe(dev), by: session)
        #expect(world.answers.count == 1 && world.answers.first?.detail["way"] == AuditValue("web"))

        world.access.passkeys(are: [])
        let gone = DeviceRequest(
            device: passkey.id, session: UUID(), address: "100.64.0.9", operation: "listQuestions", method: "GET",
            target: "/v1/questions")
        guard case .admission(.refused(.notPaired)) = try await world.access.answer(.begin(gone)) else {
            Issue.record("a removed passkey was admitted")
            return
        }
    }

    @Test func anAnswerNeedsItsRequestAndTheTrail() async throws {
        try await world.serve()
        let (_, _, question) = try await world.ask()
        let entry = try await world.entry(for: world.phone, question.id.rawValue)
        let token = try world.phone.seal(.deny, to: entry, for: mac)
        let call = DeviceCall.answer(token, to: entry.question.id, way: .answer, run: UUID())
        #expect(try await world.access.answer(call) == .refused(.notAdmitted))
        #expect(
            try await world.send(token, to: "another", from: world.phone) == .refused(.badToken), "the path's question")
        world.audit.refuseAgents("the disk is full")
        await #expect(throws: DeviceRefusalReason.auditUnavailable) { try await world.access.answerFromCloud(token) }
        #expect(try await world.entry(for: world.phone, question.id.rawValue).closing == nil)
    }

    @Test func aQuestionEndsByTheClockAndWhenNoCallWaits() async throws {
        try await world.serve()
        let (_, _, first) = try await world.ask()
        let entry = try await world.entry(for: world.phone, first.id.rawValue)
        let token = try world.phone.seal(.deny, to: entry, for: mac)
        world.agents.clock.advance(minutes: 10)
        #expect(try await world.send(token, to: entry.question.id, from: world.phone) == .refused(.questionExpired))

        let (_, _, second) = try await world.ask(ofAnother: true)
        #expect(try await world.entry(for: world.phone, second.id.rawValue).closing == nil)
        world.agents.clock.advance(minutes: 1)
        #expect(try await world.entry(for: world.phone, second.id.rawValue).closing?.reason == .withdrawn)
    }

    @Test func aRemovedDeviceReadsAndAnswersNothing() async throws {
        try await world.serve()
        let (_, _, question) = try await world.ask()
        let entry = try await world.entry(for: world.phone, question.id.rawValue)
        _ = try await world.access.removePairedDevice(world.phone.id)
        #expect(try await world.access.answer(.questions(for: world.phone.id)) == .refused(.notPaired))
        let token = try world.phone.seal(.deny, to: entry, for: mac)
        #expect(try await world.access.answerFromCloud(token), "read, and worth nothing")
        #expect(try await world.entry(for: world.tablet, question.id.rawValue).closing == nil)
    }

    // Whoever asks without end fills no phone.
    @Test func moreThanThePersonCanAnswerIsRefused() async throws {
        let dev = try await world.agents.facts(world.agents.machine())
        let session = try await world.agents.session()
        func ask(_ number: Int) async throws -> ApprovalRequest {
            try await world.agents.asked(
                .delete(MachineFacts(id: VirtualMachineID(), name: "\(dev.name)-\(number)"), by: "me"), by: session)
        }
        for number in 0..<RemoteQuestion.mostPending { _ = try await ask(number) }
        await #expect {
            _ = try await ask(RemoteQuestion.mostPending)
        } throws: { error in
            if case ServiceError.invalidInput = error { true } else { false }
        }
    }

    // MARK: - Notifications

    @Test func aDeviceTurnsItsNotificationsOnAndOff() async throws {
        try await world.serve()
        func set(_ wanted: Bool, _ account: String?) async throws -> DeviceReply {
            let request = DeviceRequest(
                device: world.phone.id, address: "", operation: "setNotifications", method: "PUT",
                target: "/v1/devices/self/notifications", isAudited: true)
            guard case .admission(.run(let run)) = try await world.access.answer(.begin(request)) else {
                throw TestFailure(description: "not admitted")
            }
            return try await world.access.answer(.change(.notify(wanted: wanted, account: account), run: run))
        }
        #expect(try await set(true, "account") == .notifications(.macUnavailable))
        await world.access.cloudAccount(is: .signedIn("account"))
        #expect(try await world.access.answer(.notifications(world.phone.id)) == .notifications(.on))
        #expect(try await set(true, "another") == .notifications(.otherAccount))
        #expect(try await set(true, nil) == .notifications(.noAccount))
        #expect(try await set(true, "account") == .notifications(.on))
        await world.access.cloudFailed(.unreachable())
        #expect(try await set(true, "account") == .notifications(.macUnavailable))
        await world.access.cloudFailed(.dataDeleted)
        #expect(try await world.access.answer(.notifications(world.phone.id)) == .notifications(.dataDeleted))
        #expect(try await set(true, "account") == .notifications(.dataDeleted), "it only connected again")
        #expect(try await set(false, nil) == .notifications(.off))
        #expect(try await set(true, "account") == .notifications(.on), "it made the zone anew")
        await world.access.cloudAccount(is: .signedOut)
        #expect(try await set(true, "account") == .notifications(.macSignedOut))
        #expect(try await set(false, nil) == .notifications(.off))
        #expect(world.store.book.device(world.phone.id)?.cloudAccount == nil)
    }
}
