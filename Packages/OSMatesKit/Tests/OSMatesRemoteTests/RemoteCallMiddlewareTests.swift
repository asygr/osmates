import Crypto
import Foundation
import HTTPTypes
import OSMatesApplication
import OSMatesDomain
import OSMatesRemoteAPI
import OSMatesRemoteProtocol
import OSMatesTesting
import OpenAPIRuntime
import Testing

@testable import OSMatesRemote

// docs/remote-protocol.md sections 3, 7, 8 and 13, with osmatesd's own half behind the middleware.
@Suite(.timeLimit(.minutes(1))) struct RemoteCallMiddlewareTests {
    static let url = URL(string: "https://studio.local:7341")!
    static let confirming = P256.Signing.PrivateKey()

    let tls = P256.Signing.PrivateKey().publicKey
    let world: DeviceWorld
    let runs = Shared(0)
    let rates = RemoteRequestRates()

    init() async throws {
        world = DeviceWorld([DeviceWorld.device(tls, confirmation: Self.confirming.publicKey)])
        _ = try await world.access.answer(.serving(DeviceListenerReport(key: .random(), port: 7341)))
    }

    var middleware: RemoteCallMiddleware {
        RemoteCallMiddleware(rules: OperationRule.all, service: world.access, rates: rates)
    }

    func caller(isPaired: Bool = true, kind: PairedDevice.Kind = .iPhone) -> RemoteCaller {
        let key = DeviceTLSKey(tls)
        return RemoteCaller(
            key: key, device: isPaired ? .init(id: key.id, fingerprint: key.fingerprint, kind: kind) : nil,
            address: "192.168.1.30")
    }

    static func request(
        _ target: String, method: HTTPRequest.Method = .post, key: String? = "0123456789abcdef"
    ) -> HTTPRequest {
        var request = HTTPRequest(method: method, scheme: "https", authority: "studio.local:7341", path: target)
        if let key { request.headerFields[.idempotencyKey] = "\"\(key)\"" }
        return request
    }

    // The work counts itself and answers with how often it ran.
    func send(
        _ request: HTTPRequest, _ operation: String, body: String? = nil, as caller: RemoteCaller? = nil,
        failing: ProblemError? = nil
    ) async throws -> (HTTPResponse, HTTPBody?) {
        try await RemoteCaller.$current.withValue(caller ?? self.caller()) {
            try await middleware.intercept(
                request, body: body.map { HTTPBody($0) }, metadata: ServerRequestMetadata(pathParameters: [:]),
                operationID: operation
            ) { [runs] _, _, _ in
                let count = runs.withLock { count -> Int in
                    count += 1
                    return count
                }
                if let failing { throw failing }
                return (
                    HTTPResponse(status: .accepted, headerFields: [.location: "/v1/jobs/\(count)"]),
                    HTTPBody("\(count)")
                )
            }
        }
    }

    func refusal(_ body: () async throws -> Void) async -> ProblemError? {
        do {
            try await body()
            return nil
        } catch { return ProblemError(answering: error) }
    }

    var ran: Int { runs.withLock { $0 } }
    var start: HTTPRequest { Self.request("/v1/machines/m1/start") }

    @Test func aStrangerAndTheWrongDeviceGetNoFurther() async throws {
        let stranger = caller(isPaired: false)
        let unpaired = await refusal { _ = try await send(start, Operations.StartMachine.id, as: stranger) }
        #expect(unpaired?.status == 401 && unpaired?.code == .deviceNotPaired)
        let watch = caller(kind: .appleWatch)
        let notAllowed = await refusal { _ = try await send(start, Operations.StartMachine.id, as: watch) }
        #expect(notAllowed?.status == 404 && notAllowed?.code == .callerNotAllowed)
        #expect(ran == 0)
        #expect(world.audit.calls.map(\.call.op) == [Operations.StartMachine.id], "the paired one's alone")
        #expect(world.audit.results.map(\.error) == ["callerNotAllowed"])
    }

    @Test func anOperationWithoutARuleDoesNotRun() async {
        let problem = await refusal { _ = try await send(start, "newOperation") }
        #expect(problem?.status == 500 && ran == 0)
    }

    @Test func aRepeatGetsTheFirstAnswerWithoutASecondRun() async throws {
        let (first, body) = try await send(start, Operations.StartMachine.id)
        let sent = try await Data(collecting: try #require(body), upTo: 100)
        let (second, again) = try await send(start, Operations.StartMachine.id)
        #expect(second == first && ran == 1)
        #expect(try await Data(collecting: try #require(again), upTo: 100) == sent)
        let other = await refusal {
            _ = try await send(Self.request("/v1/machines/m2/start"), Operations.StartMachine.id)
        }
        #expect(other?.status == 422 && other?.code == .idempotencyKeyReused && ran == 1)
        #expect(world.audit.calls.count == 3, "the repeat and the refusal have their lines too")
        #expect(world.audit.results.compactMap(\.error) == ["idempotencyKeyReused"])
    }

    @Test func aKeyIsNeededAndHasItsForm() async {
        let missing = await refusal {
            _ = try await send(Self.request("/v1/machines/m1/start", key: nil), Operations.StartMachine.id)
        }
        #expect(missing?.status == 400 && missing?.code == .idempotencyKeyMissing)
        let short = await refusal {
            _ = try await send(Self.request("/v1/machines/m1/start", key: "a b"), Operations.StartMachine.id)
        }
        #expect(short?.status == 400 && short?.code == .invalidRequest && ran == 0)
    }

    @Test func aRefusedOperationCanBeTriedWithTheSameKey() async throws {
        let problem = await refusal {
            _ = try await send(
                start, Operations.StartMachine.id, failing: ProblemError(409, .machineInUse, "In use."))
        }
        #expect(problem?.code == .machineInUse)
        #expect(world.audit.results.last?.error == "machineInUse")
        _ = try await send(start, Operations.StartMachine.id)
        #expect(ran == 2)
    }

    @Test func whatCannotBeWrittenDownDoesNotRun() async {
        world.audit.refuseAgents("the disk is full")
        let problem = await refusal { _ = try await send(start, Operations.StartMachine.id) }
        #expect(problem?.status == 503 && problem?.code == .auditUnavailable && ran == 0)
    }

    // The app's own confirmation, over the server's own challenge.
    func confirmed(
        _ request: HTTPRequest, body: String?, by key: P256.Signing.PrivateKey = confirming
    ) async throws -> HTTPResponse {
        let client = ConfirmationMiddleware(
            macID: world.keys.keys.macID, keyID: key.publicKey.thumbprint,
            sign: { try key.signature(for: $0).rawRepresentation })
        return try await client.intercept(
            request, body: body.map { HTTPBody($0) }, baseURL: Self.url,
            operationID: Operations.StartMachineFromDisk.id
        ) { request, body, _ in
            do {
                let text = if let body { try await String(collecting: body, upTo: 1000) } else { String?.none }
                return try await send(request, Operations.StartMachineFromDisk.id, body: text)
            } catch {
                let problem = ProblemError(answering: error)
                var response = HTTPResponse(status: .init(code: problem.status))
                for (name, value) in problem.fields { response.headerFields[name] = value }
                return (response, nil)
            }
        }.0
    }

    @Test(arguments: [nil, #"{"a":1}"#]) func aDangerousRequestRunsOnceItIsSigned(_ body: String?) async throws {
        let request = Self.request("/v1/machines/m1/start-from-disk")
        #expect(try await confirmed(request, body: body).status == .accepted)
        #expect(ran == 1)
        #expect(world.audit.calls.count == 1, "the challenge is no refusal")
        #expect(world.audit.calls.last?.call.detail["confirmed"] == AuditValue(true))
        // An answer that got lost is given again without asking the person again.
        let (again, _) = try await send(request, Operations.StartMachineFromDisk.id, body: body)
        #expect(again.status == .accepted && ran == 1)
    }

    enum Forgery: CaseIterable { case none, anotherKey, anotherMac, anotherKeysName, anotherBody }

    // Signed by hand, since the app's own code signs none of these.
    @Test(arguments: Forgery.allCases) func onlyThisDevicesSignatureForThisMacCounts(_ forgery: Forgery) async throws {
        let operation = Operations.StartMachineFromDisk.id
        var request = Self.request("/v1/machines/m1/start-from-disk")
        let body = #"{"a":1}"#
        let asked = await refusal { _ = try await send(request, operation, body: body) }
        #expect(asked?.status == 401 && asked?.code == .confirmationRequired)
        let nonce = try #require(asked?.challenge?.firstMatch(of: /nonce="([^"]+)"/)?.1)

        let other = P256.Signing.PrivateKey()
        let key = forgery == .anotherKey ? other : Self.confirming
        let keyID = (forgery == .anotherKeysName ? other : Self.confirming).publicKey.thumbprint
        let macID = forgery == .anotherMac ? other.publicKey.thumbprint : world.keys.keys.macID
        try await ConfirmationSignature.sign(
            &request, body: Data((forgery == .anotherBody ? "{}" : body).utf8),
            answering: ConfirmationSignature.challenge(
                for: request, hasBody: true, keyID: keyID, nonce: String(nonce), macID: macID),
            macID: macID, keyID: keyID, at: .now, sign: { try key.signature(for: $0).rawRepresentation })
        let signed = request
        let answer = await refusal { _ = try await send(signed, operation, body: body) }
        if forgery == .none {
            #expect(answer == nil && ran == 1)
            return
        }
        #expect(answer?.status == 401 && answer?.code == .confirmationRequired && ran == 0)
        let next = answer?.challenge?.firstMatch(of: /nonce="([^"]+)"/)?.1
        #expect(next != nil && next != nonce, "a new try needs a new nonce")
    }

    // What osmatesd says while it can't read its devices is no removal.
    @Test func devicesThatCannotBeReadAreAFaultOfTheMac() async throws {
        let world = DeviceWorld()
        world.store.failReads(with: ServiceError.storageFailed("damaged"))
        _ = try await world.access.answer(.serving(DeviceListenerReport(key: .random(), port: 7341)))
        let middleware = RemoteCallMiddleware(rules: OperationRule.all, service: world.access, rates: rates)
        let problem = await refusal {
            _ = try await RemoteCaller.$current.withValue(caller()) {
                try await middleware.intercept(
                    start, body: nil, metadata: ServerRequestMetadata(pathParameters: [:]),
                    operationID: Operations.StartMachine.id
                ) { _, _, _ in (HTTPResponse(status: .accepted), nil) }
            }
        }
        #expect(problem?.status == 500 && problem?.code == .internalError)
    }

    @Test func aReadIsWrittenDownWhenTheDocumentSaysSo() async throws {
        _ = try await send(Self.request("/v1/machines", method: .get, key: nil), Operations.ListMachines.id)
        #expect(world.audit.calls.isEmpty)
        _ = try await send(
            Self.request("/v1/machines/m1/clipboard", method: .get, key: nil), Operations.GetClipboard.id)
        #expect(world.audit.calls.map(\.call.op) == [Operations.GetClipboard.id] && ran == 2)
    }

    @Test func aDeviceHas16RequestsUnderWay() async throws {
        let device = try #require(caller().device?.id)
        for _ in 0..<16 { #expect(rates.enter(device)) }
        let problem = await refusal { _ = try await send(start, Operations.StartMachine.id) }
        #expect(problem?.status == 429 && ran == 0)
        rates.leave(device)
        _ = try await send(start, Operations.StartMachine.id)
        #expect(rates.enter(device), "it gave its place back")
    }
}

extension ProblemError {
    fileprivate var challenge: String? { fields.first { $0.0 == .acceptSignature }?.1 }
}
