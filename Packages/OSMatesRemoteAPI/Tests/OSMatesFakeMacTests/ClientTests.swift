import CryptoKit
import Foundation
import HTTPTypes
import OSMatesRemoteAPI
import OSMatesRemoteProtocol
import OpenAPIRuntime
import Testing

@testable import OSMatesFakeMac

private struct Canned: ClientTransport {
    var json: String
    func send(_ request: HTTPRequest, body: HTTPBody?, baseURL: URL, operationID: String) async throws -> (
        HTTPResponse, HTTPBody?
    ) {
        (HTTPResponse(status: .ok, headerFields: [.contentType: "application/json"]), HTTPBody(json))
    }
}

private struct NotTheAnswer: Error {}

@Suite(.timeLimit(.minutes(1))) struct ClientTests {
    let confirmation = P256.Signing.PrivateKey()
    let answering = P256.Signing.PrivateKey()
    var phone: Caller {
        Caller(
            id: "phone", kind: .device, confirmationKey: confirmation.publicKey, answerKey: answering.publicKey)
    }

    func confirming(_ macID: String, counting count: Counter = Counter()) -> ConfirmationMiddleware {
        ConfirmationMiddleware(macID: macID, keyID: confirmation.publicKey.thumbprint) { [confirmation] data in
            await count.add()
            return try confirmation.signature(for: data).rawRepresentation
        }
    }

    actor Counter {
        var value = 0
        func add() { value += 1 }
    }

    func key() -> String { "\"\(UUID().uuidString)\"" }

    // MARK: - Reading

    @Test func pagesOfMachines() async throws {
        let client = try FakeMac(caller: phone).client()
        var names: [String] = []
        var cursor: String?
        repeat {
            let page = try await client.listMachines(query: .init(limit: 2, cursor: cursor)).ok.body.json
            names += page.items.map(\.name)
            cursor = page.nextCursor
        } while cursor != nil
        #expect(names == ["Debian", "Windows 11", "Ubuntu CI"])
    }

    @Test func aMachineSaysWhyAnActionCannotRun() async throws {
        let client = try FakeMac(caller: phone).client()
        let machine = try await client.getMachine(path: .init(machineId: "m1")).ok.body.json
        let delete = try #require(machine.summary.actions.first { $0.kind.value1 == .delete })
        #expect(!delete.isAvailable && delete.risk.value1 == .confirm)
        #expect(delete.problem?.code.value1 == .machineRunning)
    }

    @Test func aProblemHasAStableCode() async throws {
        let client = try FakeMac(caller: phone).client()
        guard case .default(404, let answer) = try await client.getMachine(path: .init(machineId: "m9")) else {
            throw NotTheAnswer()
        }
        #expect(try answer.body.applicationProblemJson.code.value1 == .noSuchMachine)
    }

    @Test func aPictureIsSentOnce() async throws {
        let client = try FakeMac(caller: phone).client()
        let picture = try await client.getMachinePicture(path: .init(machineId: "m1")).ok
        #expect(try await Data(collecting: picture.body.png, upTo: 1024).count == 4)
        let again = try await client.getMachinePicture(
            path: .init(machineId: "m1"), headers: .init(ifNoneMatch: picture.headers.eTag))
        _ = try again.notModified
    }

    // MARK: - Changing

    @Test func aJobIsStartedOnceForOneKey() async throws {
        let mac = try FakeMac(caller: phone)
        let client = mac.client()
        let key = key()
        let first = try await client.startMachine(
            path: .init(machineId: "m1"), headers: .init(idempotencyKey: key)
        ).accepted
        let second = try await client.startMachine(
            path: .init(machineId: "m1"), headers: .init(idempotencyKey: key)
        ).accepted
        #expect(try first.body.json == second.body.json)
        #expect(first.headers.location == "/v1/jobs/j1")
        #expect(mac.api.startCount == 1)
        guard
            case .default(422, let answer) = try await client.startMachine(
                path: .init(machineId: "m2"), headers: .init(idempotencyKey: key))
        else { throw NotTheAnswer() }
        #expect(try answer.body.applicationProblemJson.code.value1 == .idempotencyKeyReused)
    }

    @Test func aKeyIsKeptForADayAndADeviceHasAThousand() async throws {
        let clock = FakeClock()
        let mac = try FakeMac(caller: phone, now: clock.read)
        let client = mac.client()
        func start(_ key: String) async throws {
            _ = try await client.startMachine(path: .init(machineId: "m1"), headers: .init(idempotencyKey: key))
                .accepted
        }
        let keys = (0..<1001).map { _ in key() }
        for key in keys.prefix(1000) { try await start(key) }
        try await start(keys[0])
        #expect(mac.api.startCount == 1000)
        try await start(keys[1000])
        try await start(keys[1])
        #expect(mac.api.startCount == 1001)
        try await start(keys[0])
        #expect(mac.api.startCount == 1002)

        clock.advance(24 * 60 * 60 - 1)
        try await start(keys[1000])
        #expect(mac.api.startCount == 1002)
        clock.advance(1)
        try await start(keys[1000])
        #expect(mac.api.startCount == 1003)
    }

    @Test func aStaleOrUntimelyChangeIsRefused() async throws {
        let client = try FakeMac(caller: phone).client()
        func update(_ tag: String, _ patch: Components.Schemas.SettingsPatch) async throws
            -> Operations.UpdateSettings.Output
        {
            try await client.updateSettings(
                path: .init(machineId: "m1"), headers: .init(ifMatch: tag), body: .applicationMergePatchJson(patch))
        }
        let tag = try await client.getSettings(path: .init(machineId: "m1")).ok.headers.eTag
        let settings = try await update(tag, .init(name: "Trixie")).ok
        #expect(try settings.body.json.name.value == "Trixie")
        guard case .default(412, _) = try await update(tag, .init(name: "Sid")) else { throw NotTheAnswer() }
        guard case .default(409, let answer) = try await update(settings.headers.eTag, .init(cpuCount: 8)) else {
            throw NotTheAnswer()
        }
        #expect(try answer.body.applicationProblemJson.code.value1 == .settingNeedsMachineOff)
    }

    @Test func textAndNoAnswer() async throws {
        let client = try FakeMac(caller: phone).client()
        let text = "Tiếng Việt, 日本語, 👩‍💻"
        _ = try await client.setClipboard(path: .init(machineId: "m1"), body: .plainText(HTTPBody(text))).noContent
        let body = try await client.getClipboard(path: .init(machineId: "m1")).ok.body.plainText
        #expect(try await String(collecting: body, upTo: 1024) == text)
    }

    @Test func aFileGoesUpAndPartOfItComesBack() async throws {
        let mac = try FakeMac(caller: phone)
        let client = mac.client()
        let folder = Components.Schemas.FolderKind(value1: .downloads)
        let chunks = AsyncStream<ArraySlice<UInt8>> { stream in
            for byte in UInt8(0)..<10 { stream.yield(ArraySlice(repeating: byte, count: 100_000)) }
            stream.finish()
        }
        let file = try await client.uploadFile(
            path: .init(machineId: "m1"), query: .init(folder: folder, name: "a.bin"),
            headers: .init(idempotencyKey: key()),
            body: .binary(HTTPBody(chunks, length: .known(1_000_000)))
        ).created.body.json
        #expect(file.sizeBytes == 1_000_000)
        let part = try await client.downloadFile(
            path: .init(machineId: "m1"), query: .init(folder: folder, path: "a.bin"),
            headers: .init(range: "bytes=999990-")
        ).partialContent
        #expect(part.headers.contentRange == "bytes 999990-999999/1000000")
        #expect(part.headers.contentDisposition == "attachment; filename*=UTF-8''a%2Ebin")
        #expect(mac.transport.requests.last?.headerFields[.range] == "bytes=999990-")
        #expect(try await Data(collecting: part.body.binary, upTo: 1024) == Data(repeating: 9, count: 10))
    }

    @Test func aSealedAnswer() async throws {
        let mac = try FakeMac(caller: phone)
        let answer = try await sealed(.init(isAllowed: false), on: mac, by: "phone", with: answering)
        let entry = try await mac.client().answerQuestion(path: .init(questionId: "q1"), body: answer).ok.body.json
        #expect(entry.closing?.reason.value1 == .denied && entry.closing?.isByCaller == true)
        #expect(mac.api.questions.answerCount == 1)
    }

    @Test func aSocketWithoutAnUpgrade() async throws {
        let client = try FakeMac(caller: phone).client()
        _ = try await client.openSocket(path: .init(ticketId: "t1")).upgradeRequired
    }

    // As a browser sends and reads them, which has no generated code.
    @Test func headerFieldsAreOnTheWireAsTheirStandardsHaveThem() async throws {
        let mac = try FakeMac(caller: phone)
        func send(_ request: HTTPRequest) async throws -> HTTPFields {
            try await mac.transport.send(request, body: nil, baseURL: URL(string: "/")!, operationID: "").0.headerFields
        }
        let key = key()
        let started = try await send(
            HTTPRequest(
                method: .post, scheme: nil, authority: nil, path: "/v1/machines/m1/start",
                headerFields: [.idempotencyKey: key]))
        #expect(started[.location] == "/v1/jobs/j1")
        let picture = try await mac.client().getMachinePicture(path: .init(machineId: "m1")).ok
        #expect(picture.headers.eTag == "\"p1\"")
        let path = try #require(mac.transport.requests.last?.path)
        let request = HTTPRequest(method: .get, scheme: nil, authority: nil, path: path)
        #expect(try await send(request)[.eTag] == "\"p1\"")
        _ = try await mac.client().startMachine(
            path: .init(machineId: "m1"), headers: .init(idempotencyKey: key)
        ).accepted
        #expect(mac.transport.requests.last?.headerFields[.idempotencyKey] == key)
        #expect(mac.api.startCount == 1)
    }

    // MARK: - Events

    @Test func eventsGoOnFromTheLastOneAfterACut() async throws {
        let mac = try FakeMac(caller: phone)
        let client = mac.client()
        func events(after id: String?, until last: String) async throws -> [EventLog.Event] {
            let body = try await client.streamEvents(headers: .init(lastEventID: id)).ok.body.textEventStream
            var events: [EventLog.Event] = []
            for try await event in body.asDecodedServerSentEventsWithJSONData(of: Components.Schemas.Event.self) {
                events.append(event)
                if event.event == last { break }
            }
            return events
        }
        #expect(try await events(after: nil, until: "caughtUp").map(\.event) == ["caughtUp"])
        mac.api.events.publish(.init(.machineChanged), .init(machineId: "m1", changed: [.init(value1: .summary)]))
        mac.api.events.publish(.init(text: "fromALaterMac"), .init())
        mac.api.events.publish(.init(.questionChanged), .init(questionId: "q1"))
        let missed = try await events(after: "r1-1", until: "caughtUp")
        #expect(missed.map(\.event) == ["fromALaterMac", "questionChanged", "caughtUp"])
        #expect(missed.last?.id == "r1-3")
        // From before the Mac's service restarted, and from beyond what it keeps.
        #expect(try await events(after: "r0-7", until: "caughtUp").map(\.event) == ["resync", "caughtUp"])
        #expect(try await events(after: "r1-9", until: "caughtUp").map(\.event) == ["resync", "caughtUp"])
    }

    @Test func aReaderThatIsTooSlowStartsAgainFromItsLastEvent() async throws {
        let log = EventLog(run: "a-b", capacity: 10, slack: 2)
        func publish(_ numbers: ClosedRange<Int>) {
            for number in numbers { log.publish(.init(text: "n\(number)"), .init()) }
        }
        publish(1...8)
        // What was missed counts apart from the slack.
        let slow = log.stream(after: "a-b-1", for: "slow")
        publish(9...12)
        var names: [String?] = []
        for await event in slow { names.append(event.event) }
        #expect(names == (2...8).map { "n\($0)" } + ["caughtUp", "n9", "n10"])
        // The log kept 3 to 12, so it goes on from 2 and not from 1.
        for (seen, first) in [("a-b-2", "n3"), ("a-b-1", "resync"), ("a-b-12", "caughtUp"), ("a-b-x", "resync")] {
            var events = log.stream(after: seen, for: "next").makeAsyncIterator()
            #expect(await events.next()?.event == first, "\(seen)")
        }
    }

    @Test func aDeviceKeepsItsTwoNewestStreams() async throws {
        let log = EventLog(run: "r1")
        let other = log.stream(after: nil, for: "watch")
        let streams = (1...3).map { _ in log.stream(after: nil, for: "phone") }
        log.publish(.init(.macChanged), .init())
        log.cut()
        var counts: [Int] = []
        for stream in streams + [other] { counts.append(await stream.reduce(0) { count, _ in count + 1 }) }
        #expect(counts == [1, 2, 2, 2])
    }

    @Test func aCutStreamEndsWithoutAnError() async throws {
        let mac = try FakeMac(caller: phone)
        let body = try await mac.client().streamEvents().ok.body.textEventStream
        var names: [String?] = []
        for try await event in body.asDecodedServerSentEventsWithJSONData(of: Components.Schemas.Event.self) {
            names.append(event.event)
            mac.api.events.cut()
        }
        #expect(names == ["caughtUp"])
    }

    // MARK: - An older reader

    @Test func unknownValuesAndFieldsAreKeptOrSkipped() async throws {
        let json = """
            {"items": [{"id": "m1", "name": "Debian", "state": "hibernating", "isTemplate": false, "mood": {"a": [1]},
              "system": "haiku", "actions": [{"kind": "teleport", "isAvailable": true, "risk": "severe", "since": 4}]}],
             "tide": "high"}
            """
        let client = Client(serverURL: URL(string: "https://mac.local")!, transport: Canned(json: json))
        let machine = try #require(try await client.listMachines().ok.body.json.items.first)
        #expect(machine.state.value1 == nil && machine.state.value2 == "hibernating")
        #expect(machine.system?.value2 == "haiku")
        #expect(machine.actions.first?.kind.value2 == "teleport")
        #expect(machine.actions.first?.risk.value2 == "severe")
    }

    @Test func aQuestionOfALaterKindKeepsTheMacsWords() async throws {
        let json = """
            {"question": {"id": "q9", "kind": "printFile", "title": "Allow “Codex” to print?", "risk": "confirm",
              "summary": [{"text": "Print "}, {"text": "a.pdf", "quotes": "printer"}], "printFile": {"pages": 3},
              "agent": {"name": "Codex", "identity": "notarized"}, "durations": [{"duration": "week", "title": "For a Week"}],
              "askedAt": "2026-12-22T10:00:00Z", "expiresAt": "2026-12-22T10:10:00Z"}, "digest": "x"}
            """
        let client = Client(serverURL: URL(string: "https://mac.local")!, transport: Canned(json: json))
        let question = try await client.getQuestion(path: .init(questionId: "q9")).ok.body.json.question
        #expect(question.kind.value1 == nil && question.kind.value2 == "printFile")
        #expect(question.summary.map(\.text).joined() == "Print a.pdf")
        #expect(question.durations?.first?.duration.text == "week" && question.durations?.first?.title == "For a Week")
        #expect(!question.canBeAllowedHere)
    }

    // MARK: - Who may

    @Test func aKeyTheMacDoesNotKnow() async throws {
        let client = try FakeMac(caller: Caller(id: "stranger", kind: .anyone)).client()
        #expect(try await client.getHello().ok.body.json.isPaired == false)
        guard case .default(401, let answer) = try await client.listMachines() else { throw NotTheAnswer() }
        #expect(try answer.body.applicationProblemJson.code.value1 == .deviceNotPaired)
        #expect(answer.headers.wwwAuthenticate?.isEmpty == false)
    }

    @Test func aWatchOnlyReadsAndAnswers() async throws {
        let mac = try FakeMac(caller: Caller(id: "watch", kind: .watch, answerKey: answering.publicKey))
        let client = mac.client()
        _ = try await client.listMachines().ok
        let answer = try await sealed(.init(isAllowed: false), on: mac, by: "watch", with: answering)
        _ = try await client.answerQuestion(path: .init(questionId: "q1"), body: answer).ok
        guard
            case .default(404, let answer) = try await client.startMachine(
                path: .init(machineId: "m1"), headers: .init(idempotencyKey: key()))
        else { throw NotTheAnswer() }
        #expect(try answer.body.applicationProblemJson.code.value1 == .callerNotAllowed)
    }

    @Test func anOperationWithoutARuleIsRefused() async throws {
        var rules = OperationRule.all
        rules["listMachines"] = nil
        guard case .default(500, _) = try await FakeMac(caller: phone, rules: rules).client().listMachines() else {
            throw NotTheAnswer()
        }
    }

    @Test func aRequestThatCannotBeReadIsAProblemToo() async throws {
        let mac = try FakeMac(caller: phone)
        let request = HTTPRequest(
            method: .post, scheme: nil, authority: nil, path: "/v1/machines/m1/agent/undo",
            headerFields: [.contentType: "application/json", .idempotencyKey: key(), .accept: "application/json"])
        var signed = request
        let body = Data(#"{"snapshotId": 4}"#.utf8)
        let (first, _) = try await mac.transport.send(
            request, body: HTTPBody(body), baseURL: URL(string: "/")!, operationID: "")
        try await ConfirmationSignature.sign(
            &signed, body: body, answering: first.headerFields[.acceptSignature], macID: mac.id,
            keyID: confirmation.publicKey.thumbprint, at: .now
        ) { try confirmation.signature(for: $0).rawRepresentation }
        let (response, answer) = try await mac.transport.send(
            signed, body: HTTPBody(body), baseURL: URL(string: "/")!, operationID: "")
        #expect(response.status == 400)
        #expect(response.headerFields[.contentType] == "application/problem+json")
        let problem = try JSONDecoder().decode(
            Components.Schemas.Problem.self, from: await Data(collecting: try #require(answer), upTo: 4096))
        #expect(problem.code.value1 == .invalidRequest)
    }

    // MARK: - Confirming

    func delete(_ client: Client, key: String) async throws -> Operations.DeleteMachine.Output {
        try await client.deleteMachine(
            path: .init(machineId: "m1"), query: .init(snapshotCount: 3), headers: .init(idempotencyKey: key))
    }

    @Test func deletingNeedsAConfirmation() async throws {
        let client = try FakeMac(caller: phone).client()
        guard case .default(401, let answer) = try await delete(client, key: key()) else { throw NotTheAnswer() }
        #expect(try answer.body.applicationProblemJson.code.value1 == .confirmationRequired)
        #expect(answer.headers.acceptSignature?.contains("nonce=") == true)
    }

    @Test func aConfirmedRequestRunsOnceAndIsNotAskedAgain() async throws {
        let mac = try FakeMac(caller: phone)
        let count = Counter()
        let client = mac.client([confirming(mac.id, counting: count)])
        let key = key()
        let job = try await delete(client, key: key).accepted.body.json
        #expect(job.kind.value1 == .delete)
        #expect(try await delete(client, key: key).accepted.body.json.id == job.id)
        #expect(await count.value == 1)
        #expect(try await client.listMachines().ok.body.json.items.count == 2)
    }

    @Test func aConfirmationWithABody() async throws {
        let mac = try FakeMac(caller: phone)
        let client = mac.client([confirming(mac.id)])
        let job = try await client.undoAgentSession(
            path: .init(machineId: "m1"), headers: .init(idempotencyKey: key()),
            body: .json(.init(snapshotId: "s1"))
        ).accepted.body.json
        #expect(job.kind.value1 == .undo)
    }

    @Test func aDeviceWithoutAPasscodeCannotConfirm() async throws {
        let mac = try FakeMac(caller: Caller(id: "old", kind: .device))
        let client = mac.client([confirming(mac.id)])
        guard case .default(409, let answer) = try await delete(client, key: key()) else { throw NotTheAnswer() }
        #expect(try answer.body.applicationProblemJson.code.value1 == .confirmationInvalid)
    }

    @Test func aClientDoesNotSignForAnotherMac() async throws {
        let client = try FakeMac(caller: phone).client([confirming("other")])
        await #expect(throws: (any Error).self) { try await delete(client, key: key()) }
    }

    @Test func aSignatureFitsOneRequestOnce() async throws {
        let mac = try FakeMac(caller: phone)
        func send(_ request: HTTPRequest) async throws -> HTTPResponse {
            try await mac.transport.send(request, body: nil, baseURL: URL(string: "/")!, operationID: "").0
        }
        func request(_ path: String) -> HTTPRequest {
            HTTPRequest(
                method: .delete, scheme: nil, authority: nil, path: path, headerFields: [.idempotencyKey: key()])
        }
        func signed(_ request: HTTPRequest, by key: P256.Signing.PrivateKey) async throws -> HTTPRequest {
            var signed = request
            let challenge = try await send(request).headerFields[.acceptSignature]
            try await ConfirmationSignature.sign(
                &signed, body: nil, answering: challenge, macID: mac.id, keyID: confirmation.publicKey.thumbprint,
                at: .now
            ) { try key.signature(for: $0).rawRepresentation }
            return signed
        }
        let one = "/v1/machines/m1?snapshotCount=3"

        var other = try await signed(request(one), by: confirmation)
        other.path = "/v1/machines/m2?snapshotCount=3"
        #expect(try await send(other).status == 401)

        var otherKey = try await signed(request(one), by: confirmation)
        otherKey.headerFields[.idempotencyKey] = key()
        #expect(try await send(otherKey).status == 401)

        #expect(try await send(signed(request(one), by: P256.Signing.PrivateKey())).status == 401)

        let good = try await signed(request(one), by: confirmation)
        #expect(try await send(good).status == 202)
        var replay = good
        replay.headerFields[.idempotencyKey] = key()
        #expect(try await send(replay).status == 401)
    }

    // The day a later Mac asks for a confirmation where this version expects none, on operations without a key.
    @Test func aConfirmationAskedForLater() async throws {
        var rules = OperationRule.all
        for id in ["updateSettings", "takeControl"] { rules[id]?.risk = .confirm }
        rules["updateSettings"]?.isRepeatSafe = true
        let count = Counter()
        let mac = try FakeMac(caller: phone, rules: rules)
        let client = mac.client([ProblemMiddleware(), confirming(mac.id, counting: count)])
        mac.api.change("m1") { $0.summary.agent = .init(name: "Claude Code", isPaused: false) }
        #expect(try await client.takeControl(path: .init(machineId: "m1")).ok.body.json.isPaused)
        let tag = try await client.getSettings(path: .init(machineId: "m1")).ok.headers.eTag
        let settings = try await client.updateSettings(
            path: .init(machineId: "m1"), headers: .init(ifMatch: tag),
            body: .applicationMergePatchJson(.init(name: "Trixie"))
        ).ok
        #expect(try settings.body.json.name.value == "Trixie")
        #expect(await count.value == 2)
    }

    @Test func aConfirmationWithoutAKeyWorksOnce() async throws {
        let mac = try FakeMac(caller: phone)
        let count = Counter()
        let client = mac.client([confirming(mac.id, counting: count)])
        for _ in 0..<2 {
            let path = Operations.ReleaseSnapshot.Input.Path(machineId: "m1", snapshotId: "s1")
            #expect(try await client.releaseSnapshot(path: path).ok.body.json.isKept == false)
        }
        #expect(await count.value == 2)
        let signed = try #require(mac.transport.requests.last)
        #expect(signed.headerFields[.signatureInput]?.contains("idempotency-key") == false)
        #expect(
            try await mac.transport.send(signed, body: nil, baseURL: URL(string: "/")!, operationID: "").0.status == 401
        )
    }

    @Test func aNonceLivesTwoMinutesAndACallerHasSixteen() async throws {
        let clock = FakeClock()
        let mac = try FakeMac(caller: phone, now: clock.read)
        func send(_ request: HTTPRequest) async throws -> HTTPResponse {
            try await mac.transport.send(request, body: nil, baseURL: URL(string: "/")!, operationID: "").0
        }
        func signed() async throws -> HTTPRequest {
            var request = HTTPRequest(
                method: .delete, scheme: nil, authority: nil, path: "/v1/machines/m1?snapshotCount=3",
                headerFields: [.idempotencyKey: key()])
            let challenge = try await send(request).headerFields[.acceptSignature]
            try await ConfirmationSignature.sign(
                &request, body: nil, answering: challenge, macID: mac.id, keyID: confirmation.publicKey.thumbprint,
                at: .now
            ) { try confirmation.signature(for: $0).rawRepresentation }
            return request
        }
        let late = try await signed()
        clock.advance(120)
        #expect(try await send(late).status == 401)

        // The refusal gave a nonce too, which 16 more push out before the first of theirs.
        let kept = try await signed()
        for _ in 1..<16 { _ = try await signed() }
        clock.advance(119)
        #expect(try await send(kept).status == 202)

        clock.advance(120)
        let pushedOut = try await signed()
        for _ in 1..<17 { _ = try await signed() }
        #expect(try await send(pushedOut).status == 401)
    }

    @Test func aBodyTooLargeAndAKeyInAnotherForm() async throws {
        let client = try FakeMac(caller: phone).client([ProblemMiddleware()])
        let path = Operations.CloneMachine.Input.Path(machineId: "m1")
        func clone(_ name: String, _ key: String) async -> String? {
            await code {
                try await client.cloneMachine(
                    path: path, headers: .init(idempotencyKey: key), body: .json(.init(name: name))
                ).accepted
            }
        }
        #expect(await clone(String(repeating: "a", count: 65 * 1024), key()) == "tooLarge")
        #expect(await clone("a", "no-quotes-around-this") == "invalidRequest")
        let text = HTTPBody(Data(count: (16 << 20) + 1))
        #expect(
            await code { try await client.setClipboard(path: .init(machineId: "m1"), body: .plainText(text)).noContent }
                == "tooLarge")
    }

    // MARK: - Answers

    func code(_ call: () async throws -> some Sendable) async -> String? {
        do { _ = try await RemoteFailure.catching { try await call() } } catch { return error.problem?.code.text }
        return nil
    }

    static let observing = Components.Schemas.GivenDecision(
        isAllowed: true, scopes: [.init(.observe)], duration: .init(.session))

    func sealed(
        _ decision: Components.Schemas.GivenDecision, on mac: FakeMac, by device: String,
        with key: P256.Signing.PrivateKey
    ) async throws -> Components.RequestBodies.Answer {
        let entry = try await mac.client().getQuestion(path: .init(questionId: "q1")).ok.body.json
        let answer = try UnsignedAnswer(
            decision, to: "q1", digest: entry.digest, macID: mac.id,
            macKey: try #require(mac.api.desk.identity.sealingKey.agreementKey), from: device,
            keyID: key.publicKey.thumbprint, at: .now)
        return .applicationJose(
            HTTPBody(try answer.sealed(key.signature(for: answer.signingInput).rawRepresentation)))
    }

    @Test func onlyATokenIsItsOwnProof() async throws {
        let json = Components.RequestBodies.Answer.json(.init(digest: "d", decision: .init(isAllowed: true)))
        let token = Components.RequestBodies.Answer.applicationJose("e30.a..b.")
        func confirm(_ client: Client, _ body: Components.RequestBodies.Answer) async -> String? {
            await code { try await client.confirmAnswer(path: .init(questionId: "q1"), body: body).ok }
        }
        let mac = try FakeMac(caller: phone)
        let client = mac.client([ProblemMiddleware()])
        #expect(await confirm(client, json) == "badToken")
        #expect(await confirm(client, token) == "badToken")
        let unconfirmed = try await sealed(Self.observing, on: mac, by: "phone", with: answering)
        #expect(await confirm(client, unconfirmed) == "badToken")
        #expect(
            await code {
                try await client.answerQuestion(
                    path: .init(questionId: "q1"), body: .json(.init(digest: "d", decision: .init(isAllowed: false)))
                ).ok
            } == "badToken")
        #expect(mac.api.questions.answerCount == 0)
        let confirmed = try await sealed(Self.observing, on: mac, by: "phone", with: confirmation)
        #expect(await confirm(client, confirmed) == nil)
        #expect(mac.api.questions.answerCount == 1)

        let page = try FakeMac(caller: Caller(id: "session", kind: .browser))
        #expect(await confirm(page.client([ProblemMiddleware()]), token) == "badToken")
        #expect(await confirm(page.client([ProblemMiddleware()]), json) == "confirmationRequired")
        #expect(page.api.questions.answerCount == 0)
    }

    @Test func aBrowserSaysNoWithoutAConfirmation() async throws {
        let mac = try FakeMac(caller: Caller(id: "session", kind: .browser))
        let client = mac.client([ProblemMiddleware()])
        func answer(_ body: Components.RequestBodies.Answer) async throws(RemoteFailure)
            -> Components.Schemas.QuestionEntry
        {
            try await RemoteFailure.catching {
                try await client.answerQuestion(path: .init(questionId: "q1"), body: body).ok.body.json
            }
        }
        #expect(await code { try await answer(.applicationJose("e30.a..b.")) } == "badToken")
        #expect(
            await code { try await answer(.json(.init(digest: "d", decision: .init(isAllowed: false)))) }
                == "questionChanged")
        let digest = try await client.getQuestion(path: .init(questionId: "q1")).ok.body.json.digest
        #expect(await code { try await answer(.json(.init(digest: digest, decision: Self.observing))) } == "notOffered")
        #expect(mac.api.questions.answerCount == 0)
        let entry = try await answer(.json(.init(digest: digest, decision: .init(isAllowed: false))))
        #expect(entry.closing?.reason.known == .denied && entry.closing?.by == "session")
        #expect(mac.api.questions.answerCount == 1)
    }

    @Test func aBrowserConfirmsOneRequestOnce() async throws {
        let mac = try FakeMac(caller: Caller(id: "session", kind: .browser))
        let client = mac.client([ProblemMiddleware()])
        func answer(_ digest: String) async throws(RemoteFailure) {
            try await RemoteFailure.catching {
                _ = try await client.confirmAnswer(
                    path: .init(questionId: "q1"),
                    body: .json(.init(digest: digest, decision: Self.observing))
                ).ok
            }
        }
        func ticket(_ digest: String) async -> String? {
            do { try await answer(digest) } catch { return error.problem?.confirmation?.ticket }
            return nil
        }
        let digest = try await client.getQuestion(path: .init(questionId: "q1")).ok.body.json.digest
        let asked = try #require(await ticket(digest))
        #expect(await ticket(digest) != nil)
        _ = try await client.confirmWithPasskey(
            body: .json(
                .init(
                    ticket: asked,
                    credential: .init(id: "a", rawId: "a", _type: "public-key", response: .init())))
        )
        .noContent
        #expect(await ticket("other") != nil)
        #expect(mac.api.questions.answerCount == 0)
        try await answer(digest)
        #expect(mac.api.questions.answerCount == 1)
        #expect(await ticket(digest) != nil)
    }

    // MARK: - Errors

    @Test func aRefusalArrivesWithTheMacsWords() async throws {
        let client = try FakeMac(caller: phone).client([ProblemMiddleware()])
        do {
            _ = try await RemoteFailure.catching {
                try await client.getMachine(path: .init(machineId: "m9")).ok.body.json
            }
            Issue.record("no refusal")
        } catch {
            #expect(error.problem?.code.known == .noSuchMachine)
            #expect(error.problem?.title == "This machine isn't on this Mac.")
        }
    }

    @Test func aLostConnectionDoesNotPrintThePassword() async throws {
        struct Lost: ClientTransport {
            func send(_ request: HTTPRequest, body: HTTPBody?, baseURL: URL, operationID: String) async throws -> (
                HTTPResponse, HTTPBody?
            ) { throw URLError(.networkConnectionLost) }
        }
        let client = Client(serverURL: URL(string: "https://mac.local")!, transport: Lost())
        func create() async throws {
            _ = try await client.createMachine(
                headers: .init(idempotencyKey: key()),
                body: .json(.init(systemId: "debian", name: "Debian", password: "correct horse")))
        }
        do { try await create() } catch { #expect("\(error)".contains("correct horse")) }
        do { try await RemoteFailure.catching { try await create() } } catch {
            #expect(!"\(error)".contains("correct horse"))
            guard case .failed("createMachine", let reason) = error else { throw NotTheAnswer() }
            #expect((reason as? URLError)?.code == .networkConnectionLost)
        }
    }

    // MARK: - A later version on either side

    @Test func anOlderMacRefusesAnOptionItDoesNotKnow() async throws {
        let mac = try FakeMac(caller: phone)
        func clone(_ json: String) async throws -> HTTPResponse.Status {
            try await mac.transport.send(
                HTTPRequest(
                    method: .post, scheme: nil, authority: nil, path: "/v1/machines/m1/clones",
                    headerFields: [
                        .contentType: "application/json", .idempotencyKey: key(), .accept: "application/json",
                    ]),
                body: HTTPBody(json), baseURL: URL(string: "/")!, operationID: ""
            ).0.status
        }
        #expect(try await clone(#"{"name": "a"}"#) == .accepted)
        #expect(try await clone(#"{"name": "a", "excludesCredentials": true}"#) == .badRequest)
        #expect(throws: DecodingError.self) {
            try JSONDecoder().decode(
                Components.Schemas.AnswerClaims.self,
                from: Data(
                    #"{"iss":"a","aud":"b","jti":"c","iat":1,"question":"q","digest":"d","decision":{"isAllowed":true,"only":["a"]}}"#
                        .utf8))
        }
    }

    @Test func aReadValueEqualsOneBuiltHere() throws {
        typealias Scope = Components.Schemas.Scope
        let read = try JSONDecoder().decode([Scope].self, from: Data(#"["observe", "gpu_admin"]"#.utf8))
        #expect(read[0] == Scope(.observe) && Set(read).contains(Scope(.observe)))
        #expect(read[1] == Scope(text: "gpu_admin") && read[1].known == nil && read[1].text == "gpu_admin")
        #expect(Scope(text: "observe") == Scope(.observe))
    }

    @Test func aQuestionWithAMemberThisAppCannotShow() throws {
        func canBeAllowed(_ more: String) throws -> Bool {
            let json = """
                {"id": "q1", "kind": "useMachine", "title": "Allow?", "summary": [], "risk": "confirm",
                  "agent": {"name": "Codex", "identity": "signed"}, "askedAt": 1, "expiresAt": 2\(more),
                  "useMachine": {"needed": [{"scope": "gpu_admin", "title": "Change the graphics driver"}], "offered": []}}
                """
            let question = try JSONDecoder().decode(Components.Schemas.Question.self, from: Data(json.utf8))
            #expect(question.useMachine?.needed.first?.title == "Change the graphics driver")
            return question.canBeAllowedHere
        }
        #expect(try canBeAllowed(""))
        #expect(try !canBeAllowed(#", "critical": ["useMachine.camera"]"#))
    }
}
