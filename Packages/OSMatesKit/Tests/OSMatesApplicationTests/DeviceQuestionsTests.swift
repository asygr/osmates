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

    // An agent asks for one scope, and what it asked with.
    func ask(
        _ scope: AgentScope = .observe, process: Int32 = 500
    ) async throws -> (session: AgentSession, dev: MachineFacts, ticket: ApprovalTicket) {
        let session = try await agents.session(process)
        let dev =
            if let known = try? await agents.supervisor.facts(of: "dev") { known } else {
                try await agents.facts(agents.machine())
            }
        let operation: AgentOperation = scope == .input ? .input(dev) : .observe(dev)
        let ticket = try await agents.ticket { try await agents.access.authorize(operation, for: session, on: dev) }
        return (session, dev, ticket)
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
        let (session, dev, ticket) = try await world.ask()
        let entry = try await world.entry(for: world.phone, ticket.id.rawValue)
        let quick = try #require(entry.question.quickAllow)
        let token = try world.phone.seal(quick, to: entry, for: mac)
        guard case .question(let closed) = try await world.send(token, to: entry.question.id, from: world.phone) else {
            Issue.record("not answered")
            return
        }
        #expect(closed.closing?.reason == .allowed && closed.closing?.isByCaller == true)
        #expect(closed.closing?.decision == quick && closed.closing?.by == "Phone")
        try await world.agents.access.authorize(.observe(dev), for: session, on: dev)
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
        let (_, _, ticket) = try await world.ask()
        let mine = try await world.entry(for: world.phone, ticket.id.rawValue)
        let theirs = try await world.entry(for: world.tablet, ticket.id.rawValue)
        _ = try await world.send(
            world.phone.seal(.deny, to: mine, for: mac), to: mine.question.id, from: world.phone)
        let late = try await world.send(
            world.tablet.seal(.deny, to: theirs, for: mac), to: theirs.question.id, from: world.tablet)
        guard case .refused(.questionClosed(let closing)) = late else {
            Issue.record("\(late)")
            return
        }
        #expect(closing.reason == .denied && closing.by == "Phone" && closing.isByCaller == false)
        await #expect(throws: ServiceError.invalidInput("Question \(ticket.id) is denied already on \"Phone\".")) {
            try await world.agents.access.answer(ticket.id, with: .deny)
        }
        #expect(world.answers.count == 1)
    }

    @Test func theMacsOwnAnswerReachesTheDevices() async throws {
        try await world.serve()
        let (_, _, ticket) = try await world.ask()
        let entry = try await world.entry(for: world.phone, ticket.id.rawValue)
        try await world.agents.access.answer(ticket.id, with: .allow(duration: .day, scopes: [.observe]))
        let closed = try await world.entry(for: world.phone, ticket.id.rawValue)
        #expect(closed.token == entry.token && closed.closing?.by == nil && closed.closing?.isByCaller == nil)
        #expect(closed.closing?.decision == RemoteDecision(isAllowed: true, scopes: [.observe], duration: .day))
    }

    @Test func manyAnswersAtOnceCountOnce() async throws {
        try await world.serve()
        let (_, _, ticket) = try await world.ask()
        let id = ticket.id.rawValue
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

    // An agent that asks for more has asked something else.
    @Test func moreScopesMakeAnotherQuestion() async throws {
        try await world.serve()
        let (_, _, ticket) = try await world.ask()
        let old = try await world.entry(for: world.phone, ticket.id.rawValue)
        let answer = try world.phone.seal(try #require(old.question.quickAllow), to: old, for: mac)
        let (_, _, same) = try await world.ask(.input)
        #expect(same.id == ticket.id)
        guard
            case .refused(.questionClosed(let closing)) = try await world.send(
                answer, to: old.question.id, from: world.phone)
        else {
            Issue.record("an Allow of less than was asked")
            return
        }
        let next = try await world.entry(for: world.phone, try #require(closing.replacedBy))
        #expect(closing.reason == .replaced && next.question.useMachine?.needed.count == 2)
        guard
            case .question = try await world.send(
                world.phone.seal(try #require(next.question.quickAllow), to: next, for: mac), to: next.question.id,
                from: world.phone)
        else {
            Issue.record("the new question can't be answered")
            return
        }
    }

    // A browser at the tailnet name, which needs no listener of the devices.
    @Test func aBrowsersAnswerCountsForItsPasskeyAndItsRequest() async throws {
        let passkey = Passkey(
            name: "Laptop", site: TailnetName("studio.tail1234.ts.net")!, credential: Data(count: 16),
            publicKey: P256.Signing.PrivateKey().publicKey.derRepresentation, addedAt: .now)
        world.access.passkeys(are: [passkey])
        let (session, dev, ticket) = try await world.ask()
        guard case .question(let entry) = try await world.access.answer(.question(ticket.id.rawValue, for: passkey.id))
        else {
            Issue.record("no question")
            return
        }
        let quick = try #require(entry.question.quickAllow)
        #expect(entry.token == nil)
        func begin(_ operation: String) async throws -> UUID {
            let request = DeviceRequest(
                device: passkey.id, session: UUID(), address: "100.64.0.9", operation: operation, method: "POST",
                target: "/v1/questions/\(entry.question.id)/answer", isAudited: true)
            guard case .admission(.run(let run)) = try await world.access.answer(.begin(request)) else {
                throw TestFailure(description: "not admitted")
            }
            return run
        }
        func answer(_ run: UUID) async throws -> DeviceReply {
            try await world.access.answer(.browserAnswer(quick, digest: entry.digest, to: entry.question.id, run: run))
        }
        let elsewhere = try await answer(begin("pauseMachine"))
        guard case .refused(.notAdmitted) = elsewhere else {
            Issue.record("\(elsewhere)")
            return
        }
        guard case .question(let closed) = try await answer(begin("answerQuestion")) else {
            Issue.record("not answered")
            return
        }
        #expect(closed.closing?.reason == .allowed && closed.closing?.isByCaller == true)
        try await world.agents.access.authorize(.observe(dev), for: session, on: dev)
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
        let (_, _, ticket) = try await world.ask()
        let entry = try await world.entry(for: world.phone, ticket.id.rawValue)
        let token = try world.phone.seal(.deny, to: entry, for: mac)
        let call = DeviceCall.answer(token, to: entry.question.id, way: .answer, run: UUID())
        #expect(try await world.access.answer(call) == .refused(.notAdmitted))
        #expect(
            try await world.send(token, to: "another", from: world.phone) == .refused(.badToken), "the path's question")
        world.audit.refuseAgents("the disk is full")
        await #expect(throws: DeviceRefusalReason.auditUnavailable) { try await world.access.answerFromCloud(token) }
        #expect(try await world.entry(for: world.phone, ticket.id.rawValue).closing == nil)
    }

    @Test func aQuestionEndsByTheClockAndWithItsAgent() async throws {
        try await world.serve()
        let (_, _, first) = try await world.ask()
        let entry = try await world.entry(for: world.phone, first.id.rawValue)
        let token = try world.phone.seal(.deny, to: entry, for: mac)
        world.agents.clock.advance(minutes: 10)
        #expect(try await world.send(token, to: entry.question.id, from: world.phone) == .refused(.questionExpired))

        let (_, _, second) = try await world.ask(process: 501)
        #expect(try await world.entry(for: world.phone, second.id.rawValue).closing == nil)
        world.agents.processes.exit(501)
        try await eventually {
            try await world.entry(for: world.phone, second.id.rawValue).closing?.reason == .withdrawn
        }
    }

    @Test func aRemovedDeviceReadsAndAnswersNothing() async throws {
        try await world.serve()
        let (_, _, ticket) = try await world.ask()
        let entry = try await world.entry(for: world.phone, ticket.id.rawValue)
        _ = try await world.access.removePairedDevice(world.phone.id)
        #expect(try await world.access.answer(.questions(for: world.phone.id)) == .refused(.notPaired))
        let token = try world.phone.seal(.deny, to: entry, for: mac)
        #expect(try await world.access.answerFromCloud(token), "read, and worth nothing")
        #expect(try await world.entry(for: world.tablet, ticket.id.rawValue).closing == nil)
    }

    // Whoever asks without end fills no phone.
    @Test func moreThanThePersonCanAnswerIsRefused() async throws {
        let dev = try await world.agents.facts(world.agents.machine())
        for process in 0..<Int32(RemoteQuestion.mostPending) {
            let session = try await world.agents.session(1000 + process)
            _ = try await world.agents.ticket {
                try await world.agents.access.authorize(.observe(dev), for: session, on: dev)
            }
        }
        let session = try await world.agents.session(2000)
        await #expect {
            try await world.agents.access.authorize(.observe(dev), for: session, on: dev)
        } throws: { error in
            if case ServiceError.invalidInput = error { true } else { false }
        }
    }

    // MARK: - Use again

    // What the phone is told an Allow gives back, once End Session made the agent ask again.
    func again(
        _ session: AgentSession, on machine: MachineFacts, creator: String? = nil
    ) async throws -> RemoteQuestion {
        let access = world.agents.access
        try await access.sessionEnded(on: machine.id, holder: session.id, creator: creator)
        let ticket = try await world.agents.ticket {
            try await access.authorize(.observe(machine), for: session, on: machine)
        }
        let question = try await world.entry(for: world.phone, ticket.id.rawValue).question
        #expect(question.kind == .useAgain)
        return question
    }

    @Test func aLastingGrantIsNoTapToGiveBack() async throws {
        try await world.serve()
        let session = try await world.agents.session()
        let dev = try await world.agents.facts(world.agents.machine())
        try await world.agents.grant([.observe, .input], on: .machine("dev"), for: .day)
        let question = try await again(session, on: dev)
        let restores = try #require(question.useAgain?.restores)
        #expect(restores.map { Set($0.scopes.map(\.scope)) } == [[.observe, .input]])
        #expect(restores.first?.duration?.duration == .day && restores.first?.shares == nil)
        #expect(question.risk == .confirm && question.quickAllow == nil)
    }

    @Test func aFolderOfTheMacIsNoTapToGiveBack() async throws {
        try await world.serve()
        let session = try await world.agents.session()
        let dev = try await world.agents.facts(world.agents.machine())
        try await world.agents.grant(
            [.observe, .hostTransfer], on: .machine("dev"), for: .always,
            folders: [FolderAllowance(path: "/Users/me/Downloads", readOnly: true)])
        let question = try await again(session, on: dev)
        let restores = try #require(question.useAgain?.restores)
        #expect(restores.map { Set($0.scopes.map(\.scope)) } == [[.observe, .hostTransfer]])
        #expect(restores.first?.shares == [.init(folder: "/Users/me/Downloads", isReadOnly: true)])
        #expect(question.risk == .confirm && question.quickAllow == nil)
    }

    @Test func whatMakingAMachineGaveIsNoTapToGiveBack() async throws {
        try await world.serve()
        let session = try await world.agents.session()
        let made = try await world.agents.facts(
            world.agents.supervisor.createMachine(
                MachineRequest(
                    name: "made", image: "debian-13", cpuCount: 2, memorySize: 2 << 30, diskSize: 8 << 30,
                    creator: session.client.key)))
        try await world.agents.grant([.lifecycle], on: .newMachines)
        let question = try await again(session, on: made, creator: session.client.key)
        let scopes = Set((question.useAgain?.restores ?? []).flatMap { $0.scopes.map(\.scope) })
        #expect(scopes == Set(AgentScope.allCases).subtracting([.hostTransfer, .network, .usb]))
        #expect(question.risk == .confirm && question.quickAllow == nil)
    }

    @Test func whatACloneLendsIsNoTapToGiveBack() async throws {
        try await world.serve()
        let session = try await world.agents.session()
        _ = try await world.agents.machine()
        try await world.agents.grant([.observe, .execAdmin], on: .machine("dev"))
        let clone = try await world.agents.facts(
            world.agents.supervisor.clone(CloneRequest(source: "dev", name: "run-1", sharesSourceAccess: true)))
        // Its own grant is what waits for the person here.
        try await world.agents.grant([.observe], on: .machine("run-1"))
        let question = try await again(session, on: clone)
        let restores = try #require(question.useAgain?.restores)
        #expect(restores.contains { Set($0.scopes.map(\.scope)) == [.observe, .execAdmin] })
        #expect(question.risk == .confirm && question.quickAllow == nil)
    }

    // The holder's own grant is gone for good, so what is left to give back is nothing.
    @Test func nothingToGiveBackIsATap() async throws {
        try await world.serve()
        let (session, dev, ticket) = try await world.ask()
        try await world.agents.access.answer(ticket.id, with: .allow(duration: .session, scopes: [.observe]))
        let question = try await again(session, on: dev, creator: session.client.key)
        #expect(question.useAgain?.restores == [] && question.risk == .ordinary)
        #expect(question.quickAllow == RemoteDecision(isAllowed: true))
    }

    // An Allow of the words before gave more, or less.
    @Test func aQuestionToUseAgainFollowsTheNextEndOfASession() async throws {
        try await world.serve()
        let access = world.agents.access
        let first = try await world.agents.session()
        let dev = try await world.agents.facts(world.agents.machine())
        let second = try await world.agents.session(501)
        let asked = try await world.agents.ticket { try await access.authorize(.observe(dev), for: second, on: dev) }
        try await access.answer(asked.id, with: .allow(duration: .session, scopes: [.observe]))
        let old = try await again(first, on: dev)
        #expect(old.useAgain?.restores.count == 1)
        let entry = try await world.entry(for: world.phone, old.id)
        let allow = try world.phone.seal(try #require(old.quickAllow), to: entry, for: mac)

        try await access.sessionEnded(on: dev.id, holder: second.id, creator: first.client.key)
        guard
            case .refused(.questionClosed(let closing)) = try await world.send(allow, to: old.id, from: world.phone)
        else {
            Issue.record("the words before still count")
            return
        }
        let next = try await world.entry(for: world.phone, try #require(closing.replacedBy)).question
        #expect(closing.reason == .replaced && next.useAgain?.restores == [])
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
