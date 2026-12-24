import CryptoKit
import Foundation
import HTTPTypes
import Hummingbird
import NIOCore
import NIOEmbedded
import OSMatesExpectations
import OSMatesRemoteAPI
import OSMatesRemoteProtocol
import OSMatesTesting
import Testing

@testable import OSMatesApplication
@testable import OSMatesDomain
@testable import OSMatesRemote

// Questions as the document has them, from osmatesd's own types to an HTTP answer (docs/remote-protocol.md section 9).
@Suite(.timeLimit(.minutes(1))) struct RemoteQuestionsTests {
    // Has one word for each question, and admits every request.
    struct Questions: DeviceCallService {
        var entries: [RemoteQuestionEntry]
        var refusal: DeviceRefusalReason?
        let calls = Shared<[DeviceCall]>([])

        func answer(_ call: DeviceCall) async throws -> DeviceReply {
            calls.withLock { $0.append(call) }
            if case .begin = call { return .admission(.run(UUID())) }
            if case .end = call { return .done }
            if let refusal { return .refused(refusal) }
            switch call {
            case .questions: return .questions(entries)
            case .question(let id, _), .answer(_, let id, _, _):
                guard let entry = entries.first(where: { $0.question.id == id }) else {
                    return .refused(.noSuchQuestion)
                }
                return .question(entry)
            case .change(.notify, _): return .notifications(.otherAccount)
            default: return .done
            }
        }
    }

    static let machine = VirtualMachineID()
    static let start = Date(timeIntervalSince1970: 1_800_000_000)

    static func subjects() throws -> [ApprovalSubject] {
        let share = SharedFolder(name: "work", folder: URL(filePath: "/Users/me/Work"), readOnly: true)
        return [
            .machine(machine, name: "dev", shares: [share]), .newMachines, .folder(path: "/Users/me", access: .into),
            .file(path: "/Users/me/a.iso", access: .from), .deleteMachine(machine, name: "dev", snapshots: 1),
            .forward(
                machine, name: "dev",
                forwards: [PortForward(transport: .udp, hostPort: 8080, guest: .localhost, guestPort: 80)]),
            .destination(machine, name: "dev", rule: try EgressRule("tcp example.com:443"), reason: "to install"),
            .usb(machine, name: "dev", device: USBDeviceKey(vendorID: 1, productID: 2, serial: "3", name: "Key")),
        ]
    }

    static func entries(for device: RemoteDeviceID = DeviceTLSKey.random().id) throws -> [RemoteQuestionEntry] {
        let keys = FakeMacRemoteKeyStore().keys
        var ledger = QuestionLedger()
        let client = AgentClient(
            key: "team:a", kind: .team, name: "claude-code", organization: "Example", reportedName: "Claude Code")
        let asked = try subjects().enumerated().map { index, subject in
            AskedQuestion(
                ApprovalRequest(
                    sequence: UInt64(index + 1), client: client, subject: subject, createdAt: start))
        }
        ledger.follow(asked, at: 1, now: start)
        return try ledger.list(for: device, signedBy: keys.signing)
    }

    static func json(_ value: some Encodable) throws -> NSDictionary {
        try #require(JSONSerialization.jsonObject(with: QuestionToken.encode(value)) as? NSDictionary)
    }

    // Two sets of types, one for osmatesd and one from the document: nothing of a question gets lost between them.
    @Test func osmatesdsQuestionsAreTheDocuments() throws {
        let entries = try Self.entries()
        #expect(entries.count == RemoteQuestion.Kind.allCases.count)
        for entry in entries {
            let read = try Components.Schemas.QuestionEntry(entry)
            #expect(try Self.json(read) == Self.json(entry), "\(entry.question.kind)")
            #expect(read.question.kind.known != nil && read.question.canBeAllowedHere)
        }
        let closing = RemoteClosing(
            reason: .replaced, at: Self.start, by: "Phone", isByCaller: false,
            decision: RemoteDecision(isAllowed: true, duration: .always))
        #expect(try Self.json(Components.Schemas.Closing(closing)) == Self.json(closing))
    }

    // MARK: - The operations

    static let phone = RemoteAPITests.phone

    static func respond(
        _ service: Questions, _ method: HTTPTypes.HTTPRequest.Method, _ path: String,
        _ type: String = "application/json", _ body: String = "", as device: DeviceListenerState.Device = phone
    ) async throws -> (status: Int, body: [String: Any]) {
        let api = try RemoteAPI(service: service)
        var head = HTTPTypes.HTTPRequest(method: method, scheme: "https", authority: "studio", path: path)
        head.headerFields[.contentType] = type
        let response = try await api.respond(
            to: Request(head: head, body: RequestBody(buffer: ByteBuffer(string: body))),
            from: { RemoteCaller(key: RemoteAPITests.key, device: device, address: "192.168.1.30") },
            on: NIOAsyncTestingChannel())
        let writer = RemoteAPITests.Collector()
        try await response.body.write(writer)
        let json = try JSONSerialization.jsonObject(with: Data(writer.text.utf8)) as? [String: Any]
        return (response.status.code, try #require(json))
    }

    @Test func aListComesInPages() async throws {
        let entries = try Self.entries()
        var (seen, path) = ([String](), "/v1/questions?limit=3")
        for _ in 0..<3 {
            let (status, body) = try await Self.respond(Questions(entries: entries), .get, path)
            let items = try #require(body["items"] as? [[String: Any]])
            #expect(status == 200 && items.count <= 3)
            seen += items.compactMap { ($0["question"] as? [String: Any])?["id"] as? String }
            guard let next = body["nextCursor"] as? String else { break }
            path = "/v1/questions?limit=3&cursor=\(next)"
        }
        #expect(seen == entries.map(\.question.id))
        #expect(try await Self.respond(Questions(entries: entries), .get, "/v1/questions?cursor=gone").status == 400)
        #expect(try await Self.respond(Questions(entries: entries), .get, "/v1/questions?limit=201").status == 400)
    }

    @Test(arguments: [("answer", RemoteAnswerWay.answer), ("confirmed-answer", .confirmed)])
    func aTokenGoesToOSMatesdAsItCame(_ path: String, _ way: RemoteAnswerWay) async throws {
        let service = Questions(entries: try Self.entries())
        let id = service.entries[0].question.id
        let (status, body) = try await Self.respond(
            service, .post, "/v1/questions/\(id)/\(path)", "application/jose", "a.b..c.")
        #expect(status == 200 && (body["question"] as? [String: Any])?["id"] as? String == id)
        #expect(
            service.calls.withLock { $0 }.contains {
                if case .answer("a.b..c.", id, way, _) = $0 { true } else { false }
            })
        // JSON is a browser's, and a phone never gets that far with it.
        let refused = try await Self.respond(service, .post, "/v1/questions/\(id)/\(path)", body: #"{"digest":"a"}"#)
        #expect(refused.status == 400 && refused.body["code"] as? String == "badToken")
    }

    @Test(arguments: [
        (DeviceRefusalReason.noSuchQuestion, 404, "noSuchQuestion"), (.questionExpired, 410, "questionExpired"),
        (.questionChanged, 409, "questionChanged"), (.notOffered, 409, "notOffered"), (.badToken, 400, "badToken"),
    ]) func eachRefusalHasItsCode(_ reason: DeviceRefusalReason, _ status: Int, _ code: String) async throws {
        let service = Questions(entries: [], refusal: reason)
        let answer = try await Self.respond(service, .post, "/v1/questions/q/answer", "application/jose", "a")
        #expect(answer.status == status && answer.body["code"] as? String == code)
    }

    @Test func whoeverComesLateLearnsWhoWasFirst() async throws {
        let closing = RemoteClosing(reason: .denied, at: Self.start, by: "Tablet", isByCaller: false, decision: .deny)
        let service = Questions(entries: [], refusal: .questionClosed(closing))
        let (status, body) = try await Self.respond(service, .post, "/v1/questions/q/answer", "application/jose", "a")
        #expect(status == 409 && (body["closing"] as? [String: Any])?["by"] as? String == "Tablet")
    }

    @Test func notificationsSayWhyNot() async throws {
        let account = Base64URL.encode(Data(repeating: 1, count: 32))
        let (status, body) = try await Self.respond(
            Questions(entries: []), .put, "/v1/devices/self/notifications",
            body: #"{"questions":true,"cloudAccount":"\#(account)"}"#)
        #expect(status == 200 && body["questions"] as? Bool == false)
        #expect((body["problem"] as? [String: Any])?["code"] as? String == "notificationsUnavailable")
        let wrong = try await Self.respond(
            Questions(entries: []), .put, "/v1/devices/self/notifications",
            body: #"{"questions":true,"cloudAccount":"me"}"#)
        #expect(wrong.status == 400)
    }
}

extension RemoteQuestionsTests {
    static func respond(
        _ service: Questions, _ method: HTTPTypes.HTTPRequest.Method, _ path: String, body: String
    ) async throws -> (status: Int, body: [String: Any]) {
        try await respond(service, method, path, "application/json", body)
    }
}
