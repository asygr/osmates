import Crypto
import Foundation
import HTTPTypes
import Hummingbird
import NIOCore
import NIOEmbedded
import OSMatesApplication
import OSMatesDomain
import OSMatesExpectations
import OSMatesMCP
import OSMatesRemoteProtocol
import OSMatesTesting
import Testing

@testable import OSMatesRemote

// `/mcp` of the remote API: the programs of a paired Mac, and nobody else (docs/remote-protocol.md, An agent on another
// Mac).
@Suite(.timeLimit(.minutes(1))) struct RemoteAgentsTests {
    let opener = FakeRemoteSessionOpener()
    let calls = FixedCalls()
    let mac = RemoteAPITests.device(RemoteAPITests.key, kind: .mac)
    let endpoint: MCPEndpoint
    let api: RemoteAPI

    init() throws {
        endpoint = MCPEndpoint(
            rules: .devices, opener: opener,
            makeServer: MCPEndpoint.sessionServer(version: "1.0", recognizer: FakeTextRecognizer(), macName: "Studio"))
        api = try RemoteAPI(
            service: calls, operations: RemoteOperations(service: calls), agents: endpoint)
    }

    static func agent(_ key: String = "com.example.agent") throws -> String {
        try AgentField(identity: .signed, key: key, name: "Example Agent", signer: "Example Inc.").field()
    }

    static let initialize = """
        {"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},\
        "clientInfo":{"name":"Says It Is Another","version":"1"}}}
        """

    func send(
        _ body: String, method: HTTPTypes.HTTPRequest.Method = .post, agent: [String], session: String? = nil,
        as device: DeviceListenerState.Device?, on channel: NIOAsyncTestingChannel = NIOAsyncTestingChannel(),
        to next: MCPEndpoint? = nil
    ) async throws -> (status: Int, session: String?, text: String) {
        var head = HTTPTypes.HTTPRequest(method: method, scheme: "https", authority: "192.168.1.20", path: "/mcp")
        head.headerFields[.contentType] = "application/json"
        head.headerFields[.accept] = "application/json, text/event-stream"
        head.headerFields[HTTPTypes.HTTPField.Name("MCP-Protocol-Version")!] = "2025-06-18"
        for field in agent { head.headerFields.append(.init(name: .osmatesAgent, value: field)) }
        let name = HTTPTypes.HTTPField.Name("Mcp-Session-Id")!
        head.headerFields[name] = session
        let api = try next.map {
            try RemoteAPI(service: calls, operations: RemoteOperations(service: calls), agents: $0)
        }
        let response = try await (api ?? self.api).respond(
            to: Request(head: head, body: RequestBody(buffer: ByteBuffer(string: body))),
            from: { RemoteCaller(key: RemoteAPITests.key, device: device, address: "192.168.1.20") }, on: channel)
        let writer = RemoteAPITests.Collector()
        try await response.body.write(writer)
        return (response.status.code, response.headers[name], writer.text)
    }

    @Test func aProgramGetsAReadOnlySessionUnderItsMacsName() async throws {
        let (status, session, text) = try await send(Self.initialize, agent: [Self.agent()], as: mac)
        #expect(status == 200 && session != nil && text.contains(#""serverInfo""#))
        let hello = try #require(opener.opened.first?.hello)
        guard case .device(let id, let program) = hello.credential else {
            Issue.record("\(hello.credential)")
            return
        }
        #expect(id == mac.id && program.profile == .readOnly && hello.reportedName == "Says It Is Another")
        #expect(program.client.key == "com.example.agent" && program.client.kind == .team)
        #expect(program.client.name == "Example Agent" && program.client.organization == "Example Inc.")
    }

    @Test func aSessionBelongsToOneProgramOfOneMac() async throws {
        let session = try #require(try await send(Self.initialize, agent: [Self.agent()], as: mac).session)
        let list = #"{"jsonrpc":"2.0","id":2,"method":"tools/list"}"#
        let own = try await send(list, agent: [Self.agent()], session: session, as: mac)
        #expect(own.status == 200 && own.text.contains(#""tools""#))
        let otherProgram = try await send(list, agent: [Self.agent("com.example.other")], session: session, as: mac)
        #expect(otherProgram.status == 404)
        let otherMac = RemoteAPITests.device(.random(), kind: .mac)
        #expect(try await send(list, agent: [Self.agent()], session: session, as: otherMac).status == 404)
        #expect(try await send("", method: .delete, agent: [Self.agent()], session: session, as: mac).status == 200)
        #expect(try await send(list, agent: [Self.agent()], session: session, as: mac).status == 404)
    }

    @Test func aRequestThatDoesNotNameItsProgramGetsNoSession() async throws {
        let agent = try Self.agent()
        for fields in [[], ["identity=signed"], ["identity=guest, key=%\"a\", name=%\"A\""], [agent, agent]] {
            let answer = try await send(Self.initialize, agent: fields, as: mac)
            #expect(answer.status == 400 && answer.text.contains("invalidRequest"))
        }
        // A key that would pass for a token's or another Mac's.
        let forged = try Self.agent("remote:mac-1:com.example.agent")
        #expect(try await send(Self.initialize, agent: [forged], as: mac).status == 400)
        #expect(opener.opened.isEmpty)
        let refused = calls.calls.withLock { $0 }.filter {
            if case .refused(let asked, "invalidRequest") = $0 { asked.operation == "mcp" } else { false }
        }
        #expect(refused.count == 5)
    }

    @Test(arguments: [PairedDevice.Kind.iPhone, .iPad, .appleWatch]) func otherDevicesHaveNoAgents(
        _ kind: PairedDevice.Kind
    ) async throws {
        let device = RemoteAPITests.device(RemoteAPITests.key, kind: kind)
        let answer = try await send(Self.initialize, agent: [Self.agent()], as: device)
        #expect(answer.status == 404 && answer.text.contains("callerNotAllowed"))
        #expect(try await send(Self.initialize, agent: [Self.agent()], as: nil).status == 401)
        #expect(opener.opened.isEmpty)
    }

    // The next helper has the client's name for osmatesd, which would open the session for no other.
    @Test func aSessionGoesToTheNextHelper() async throws {
        let session = try await send(Self.initialize, agent: [Self.agent()], as: mac).session
        let handed = try #require(await endpoint.drain().first)
        #expect(handed.mcpSession == session && handed.client?.key == "com.example.agent")
        #expect(handed.credential == .device(mac.id, client: "com.example.agent") && handed.profile != nil)
        #expect(try await send(Self.initialize, agent: [Self.agent()], as: mac).status == 503)

        let next = MCPEndpoint(
            rules: .devices, opener: opener,
            makeServer: MCPEndpoint.sessionServer(version: "1.0", recognizer: FakeTextRecognizer(), macName: "Studio"))
        await next.keep(open: [handed.id], detached: [handed], sequence: 1)
        let list = #"{"jsonrpc":"2.0","id":2,"method":"tools/list"}"#
        let other = try await send(
            list, agent: [Self.agent("com.example.other")], session: session, as: mac, to: next)
        #expect(other.status == 404)
        let own = try await send(list, agent: [Self.agent()], session: session, as: mac, to: next)
        #expect(own.status == 200 && own.text.contains(#""tools""#))
        #expect(opener.opened.last?.hello.resuming == handed.id)
    }

    // An older client's GET stream stays open, with a heartbeat, until its connection ends.
    @Test func aStreamEndsWithItsConnection() async throws {
        let session = try #require(try await send(Self.initialize, agent: [Self.agent()], as: mac).session)
        let channel = NIOAsyncTestingChannel()
        async let stream = send("", method: .get, agent: [Self.agent()], session: session, as: mac, on: channel)
        try await Task.sleep(for: .milliseconds(50))
        try await channel.close().get()
        #expect(try await stream.status == 200)
    }
}
