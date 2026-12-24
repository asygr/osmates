import Foundation
import NIOCore
import NIOEmbedded
import OSMatesApplication
import OSMatesDomain
import OSMatesTesting

@testable import OSMatesRemote

// What a device's key sends once TLS is up, byte for byte through the listener's own pipeline: every answer is one the
// contract has, and a key the Mac doesn't know gets nothing but what anyone may call (ADR-0103, ADR-0263). The first
// byte's low bit makes the key a paired device's, and its next one that device a Mac, whose programs reach `/mcp`.
enum RemoteAPIFuzz {
    static let statuses: Set<Int> = [200, 202, 204, 400, 401, 404, 409, 413, 431]
    static let key = DeviceTLSKey.random()
    static let phone = DeviceListenerState.Device(id: key.id, fingerprint: key.fingerprint, kind: .iPhone)

    static let laptop = DeviceListenerState.Device(id: key.id, fingerprint: key.fingerprint, kind: .mac)

    // Has one answer for whatever a program was let through with.
    struct Agents: DeviceMCPEndpoint {
        func respond(
            to head: HTTPHead, body: Data, peer: String, of client: AgentClient, on mac: RemoteDeviceID
        ) async -> HTTPReply {
            guard DeviceMCPHello(client: client, profile: .readOnly).checked?.client == client, mac == key.id else {
                fatalError("remote-api-http: a program osmatesd wouldn't take")
            }
            return .answer(.accepted)
        }

        func keep(open: Set<RemoteSessionID>, detached: [RemoteDetachedSession], sequence: UInt64) async {}
        func sweep() async {}
        func drain() async -> [RemoteDetachedSession] { [] }
        func closeAll() async {}
    }

    // Less than the listener takes, so that an input can pass it.
    static let header = 1024

    // The rates are RemoteAPITests'.
    static let api: RemoteAPI = {
        do {
            return try RemoteAPI(
                service: FixedCalls(), operations: RemoteOperations(service: FixedCalls()),
                rates: RemoteRequestRates(limits: RemoteRequestRates.Limits(strangers: .max, device: 1, burst: .max)),
                agents: Agents())
        } catch { fatalError("remote-api-http: \(error)") }
    }()

    static let target = FuzzTarget(
        name: "remote-api-http", maximumSize: 4096,
        tokens: [
            "GET /hello HTTP/1.1\r\n", "POST /v1/pairings HTTP/1.1\r\n", "GET /v1/mac HTTP/1.1\r\n",
            "PATCH /v1/devices/self HTTP/1.1\r\n", "DELETE /v1/machines/m1 HTTP/1.1\r\n", "HEAD ", "?wait=30",
            "?cursor=", "%2F", "Host: studio\r\n", "Content-Type: application/json\r\n",
            "Content-Type: application/octet-stream\r\n", "Content-Type: text/plain\r\n", "Content-Length: ",
            "Transfer-Encoding: chunked\r\n", "Connection: close\r\n", "Connection: Upgrade\r\nUpgrade: websocket\r\n",
            "Expect: 100-continue\r\n", "Idempotency-Key: \"", "Accept: application/json\r\n", "0\r\n\r\n", "\r\n\r\n",
            "POST /v1/machines/m1/start-from-disk HTTP/1.1\r\n", "Signature-Input: osmates=(\"@method\"",
            ";tag=\"osmates-confirm:", "Signature: osmates=:", "Content-Digest: sha-256=:",
            "POST /mcp HTTP/1.1\r\n", "OSMates-Agent: identity=signed", ", key=%\"", ", name=%\"", ", signer=%\"",
            "POST /v1/questions/q1/answer HTTP/1.1\r\n", "Content-Type: application/jose\r\n",
        ].map { Array($0.utf8) },
        seeds: seeds
    ) { bytes in
        let input = Array(bytes)
        let done = DispatchSemaphore(value: 0)
        Task {
            do { try await run(input) } catch { fatalError("remote-api-http: \(error)") }
            done.signal()
        }
        done.wait()
    }

    // The statuses of the answers. The peer closes its side after its bytes, so each whole request has been answered
    // once `handle` returns.
    @discardableResult static func run(_ input: [UInt8]) async throws -> [Int] {
        guard let first = input.first else { return [] }
        let caller = RemoteCaller(
            key: key, device: first & 1 == 0 ? nil : first & 2 == 0 ? phone : laptop, address: "192.168.1.30")
        var limits = RemoteAPIListener.Limits()
        limits.header = header
        let http = RemoteHTTPChannel(
            requests: RemoteAPIListener.requests(api, caller: { _ in caller }), limits: limits, sockets: { _ in nil },
            identify: { _ in true }, caller: { _, _ in caller }, whenRemoved: { _, _ in true })
        let channel = NIOAsyncTestingChannel()
        let kind = try await channel.eventLoop.submit { try http.setup(channel: channel) }.get()
        async let served: Void = http.serve(kind)
        try await channel.connect(to: SocketAddress(ipAddress: "127.0.0.1", port: 1)).get()
        // Throws what the pipeline didn't take, which is the unread rest of a request that can't be read.
        _ = try? await channel.writeInbound(ByteBuffer(bytes: input.dropFirst()))
        channel.pipeline.fireUserInboundEventTriggered(ChannelEvent.inputClosed)
        await served

        var output = Data()
        while let part = try await channel.readOutbound(as: ByteBuffer.self) {
            output.append(contentsOf: part.readableBytesView)
        }
        // An answer to HEAD has the length of a body that isn't there.
        let hasHead = Data(input).firstRange(of: Data("HEAD".utf8)) != nil
        var found: [Int] = []
        while !output.isEmpty {
            guard let (answer, length) = RemoteAPIClient.answer(in: output) else {
                if hasHead { return found }
                fatalError("remote-api-http: an answer that can't be read")
            }
            check(answer, caller)
            found.append(answer.status)
            if hasHead { return found }
            output = Data(output.dropFirst(length))
        }
        return found
    }

    static func check(_ answer: RemoteAPIClient.Answer, _ caller: RemoteCaller) {
        guard statuses.contains(answer.status) else { fatalError("remote-api-http: an answer of \(answer.status)") }
        if answer.status == 200, answer.isPaired != (caller.device != nil), !answer.body.isEmpty {
            fatalError("remote-api-http: hello took the caller for another")
        }
        if answer.status == 202, caller.device?.kind != .mac {
            fatalError("remote-api-http: a program got through that no Mac sent")
        }
        if ![200, 202, 204].contains(answer.status), answer.fields["content-type"] != "application/problem+json" {
            fatalError("remote-api-http: a refusal without its problem")
        }
        if answer.status == 401, caller.device != nil || answer.fields["www-authenticate"] == nil {
            fatalError("remote-api-http: a paired device was refused, or without the header a 401 has")
        }
    }

    static func seed(_ label: String, paired: Bool, _ text: String) -> FuzzSeed {
        FuzzSeed(label, [paired ? 1 : 0] + Array(text.utf8))
    }

    static func program(_ label: String, _ kind: UInt8, _ fields: String) -> FuzzSeed {
        FuzzSeed(label, [kind] + Array(request("POST /mcp", fields, body: "{}").utf8))
    }

    static let agent = #"OSMates-Agent: identity=signed, key=%"a", name=%"Agent %c3%a9", signer=%"Example""# + "\r\n"

    static func request(_ line: String, _ fields: String = "", body: String = "") -> String {
        let length = body.isEmpty ? "" : "Content-Type: application/json\r\nContent-Length: \(body.utf8.count)\r\n"
        return "\(line) HTTP/1.1\r\nHost: studio\r\n\(fields)\(length)\r\n\(body)"
    }

    static let pairing = """
        {"method":"compare","commitment":"YQ","device":{"name":"Phone","kind":"iPhone"},\
        "keys":{"answer":{"kty":"EC","crv":"P-256","x":"YQ","y":"YQ"}}}
        """

    // The curve's own generator is a point as good as another.
    static let point = """
        {"kty":"EC","crv":"P-256","x":"axfR8uEsQkf4vOblY6RA8ncDfYEt6zOg9KE5RdiYwpY",\
        "y":"T-NC4v4af5uO5-tKfA-eFivOM1drMV7Oy7ZAaDe_UfU"}
        """
    static let wholePairing = """
        {"method":"compare","commitment":"cs1uhCLEB_ttCYaQ8RMLfe1-wvf14dML2dUh8BU2N5M",\
        "device":{"name":"Phone","kind":"iPhone","model":"iPhone18,1"},"keys":{"answer":\(point),"sealing":\(point)}}
        """

    static let confirmation = """
        Idempotency-Key: "2f9c1d3e-5b7a-4c8d-9e0f-1a2b3c4d5e6f"\r\n\
        Signature-Input: osmates=("@method" "@path" "@query" "idempotency-key");created=1800000000;keyid="k";nonce="n"\
        ;tag="osmates-confirm:m"\r\nSignature: osmates=:AAAA:\r\n
        """

    static let seeds: [FuzzSeed] = [
        seed("hello", paired: false, request("GET /hello")),
        seed("hello-paired", paired: true, request("GET /hello")),
        seed("two-requests", paired: false, request("GET /hello") + request("GET /v1/machines")),
        seed("mac-unknown", paired: false, request("GET /v1/mac")),
        seed("mac", paired: true, request("GET /v1/mac")),
        seed("pairing", paired: false, request("POST /v1/pairings", body: pairing)),
        seed("pairing-whole", paired: false, request("POST /v1/pairings", body: wholePairing)),
        seed("confirmation", paired: true, request("POST /v1/machines/m1/start-from-disk", confirmation)),
        seed("pairing-wrong", paired: false, request("POST /v1/pairings", body: "{}")),
        seed(
            "chunked", paired: true,
            request(
                "GET /v1/mac", "Transfer-Encoding: chunked\r\n") + "5\r\nhello\r\n0\r\n\r\n"),
        seed(
            "upload", paired: true,
            request(
                "POST /v1/machines/m1/files?folder=documents&name=a",
                "Idempotency-Key: \"2f9c1d3e-5b7a-4c8d-9e0f-1a2b3c4d5e6f\"\r\n"
                    + "Content-Type: application/octet-stream\r\nContent-Length: 4\r\n") + "abcd"),
        program("mcp", 3, agent),
        program("mcp-without-its-program", 3, ""),
        program("mcp-of-a-token", 3, #"OSMates-Agent: identity=signed, key=%"remote:a", name=%"A""# + "\r\n"),
        program("mcp-from-a-phone", 1, agent),
        seed("questions", paired: true, request("GET /v1/questions?limit=2")),
        seed(
            "answer", paired: true,
            request(
                "POST /v1/questions/q1/answer", "Content-Type: application/jose\r\nContent-Length: 6\r\n") + "a..b.c"),
        seed("answer-as-json", paired: true, request("POST /v1/questions/q1/confirmed-answer", body: "{}")),
        seed("query-without-value", paired: true, request("GET /v1/machines/m1/files?folder&other=")),
        seed("no-route", paired: true, request("GET /v2/mac")),
        seed("long-header", paired: true, request("GET /hello", "X: \(String(repeating: "a", count: header))\r\n")),
        seed("garbage", paired: false, "\u{16}\u{3}\u{1}hello\r\n\r\n"),
        seed(
            "half-a-body", paired: false,
            request("POST /v1/pairings", "Content-Type: application/json\r\nContent-Length: 40\r\n") + "{\"a\":"),
    ]
}
