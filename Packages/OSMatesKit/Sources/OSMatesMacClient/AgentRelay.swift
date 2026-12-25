import Foundation
import HTTPTypes
import OSMatesApplication
import OSMatesDomain
import OSMatesMCP
import OSMatesMobileClient
import OSMatesMobileDomain
import OSMatesRemoteProtocol
import OpenAPIRuntime
import Synchronization

extension MacRelay {
    // A program's lines of MCP over stdio as requests of the other Mac's `/mcp`, and its answers as lines. Returns once
    // the program closed its input and the last answers came, or the other end went.
    public func serveAgent(
        _ hello: DeviceMCPHello, on mac: OSMatesMobileDomain.PairedMac, over program: any LineChannel
    ) async {
        defer { program.close() }
        guard let field = try? AgentField(hello.client)?.field() else {
            await program.send(RelayLine.encode(RelayReply.failed(.unreachable)))
            return
        }
        let door = MacDoor { [identity, agent] () async throws(MacFailure) in
            try await ReachedMac.reach(mac, with: identity, agent: agent)
        }
        let relay = AgentRelay(door: door, field: field, agent: agent.text, mac: mac.name, program: program)
        await withTaskCancellationHandler {
            do throws(MacFailure) {
                let address = try await door.open().address
                if await program.send(RelayLine.encode(RelayReply.reached(address))) { await relay.run() }
            } catch {
                await program.send(RelayLine.encode(RelayReply.failed(error)))
            }
        } onCancel: {
            Task { await relay.cancel() }
        }
        await door.close()
    }
}

extension AgentField {
    // Nil for a guest's program or a client of osmates-remoted, which don't come this way.
    init?(_ client: AgentClient) {
        let identity: Identity
        switch client.kind {
        case .team: identity = .signed
        case .apple: identity = .apple
        case .adHoc: identity = .adHoc
        case .unsigned: identity = .unsigned
        case .unidentified: identity = .unidentified
        case .guest, .remote: return nil
        }
        self.init(
            identity: identity, key: client.key, name: client.name, signer: client.signer,
            reportedName: client.reportedName)
    }
}

// The connection of the moment. A Mac that moved to another address is looked for again.
actor MacDoor {
    private let reach: @Sendable () async throws(MacFailure) -> ReachedMac
    private var opening: Task<Result<ReachedMac, MacFailure>, Never>?
    private var isClosed = false

    init(reach: @escaping @Sendable () async throws(MacFailure) -> ReachedMac) {
        self.reach = reach
    }

    func open() async throws(MacFailure) -> ReachedMac {
        guard !isClosed else { throw .unreachable }
        let task =
            opening
            ?? Task { [reach] in
                do throws(MacFailure) { return .success(try await reach()) } catch { return .failure(error) }
            }
        opening = task
        let found = await task.value
        if case .failure = found, opening == task { opening = nil }
        return try found.get()
    }

    func lost() async {
        let gone = opening
        opening = nil
        if case .success(let mac)? = await gone?.value { mac.close() }
    }

    // For good.
    func close() async {
        isClosed = true
        opening?.cancel()
        await lost()
    }
}

// The client's side of MCP's Streamable HTTP, both eras.
actor AgentRelay {
    static let path = "/mcp"
    // As long as the longest answer over stdio.
    static let longestAnswer = 16 << 20
    static let internalError = -32603

    private let door: MacDoor
    private let field: String
    private let agent: String
    private let mac: String
    private let program: any LineChannel
    // An older client's, from the answer to its initialize.
    private var session: String?
    private var version: String?
    private var listening: Task<Void, Never>?
    private var running: [JSONValue: Task<Void, Never>] = [:]

    init(door: MacDoor, field: String, agent: String, mac: String, program: any LineChannel) {
        self.door = door
        self.field = field
        self.agent = agent
        self.mac = mac
        self.program = program
    }

    func run() async {
        for await line in program.lines {
            guard let message = try? JSONRPCMessage(parsing: line) else {
                await write(
                    JSONRPCMessage.error(
                        JSONRPCError(code: JSONRPCError.parseError, message: "The message is not valid JSON-RPC."),
                        id: nil))
                continue
            }
            await take(message, line)
        }
        for task in running.values { await task.value }
        listening?.cancel()
        if session != nil { _ = try? await send(.delete, nil, nil) }
    }

    // Ends `run` without an answer to the calls under way.
    func cancel() async {
        for task in running.values { task.cancel() }
        await door.close()
    }

    private func take(_ message: JSONRPCMessage, _ line: Data) async {
        guard let id = message.id, message.method != nil else {
            if message.method == "notifications/cancelled", isModern(message) || session == nil,
                let request = message.params?["requestId"]
            {
                // Over HTTP a client cancels by leaving the answer's stream.
                running[request]?.cancel()
                return
            }
            // In the program's order: a session starts with its notifications/initialized.
            if let (_, body) = try? await send(.post, message, line), let body {
                _ = try? await Data(collecting: body, upTo: Self.longestAnswer)
            }
            return
        }
        let task = Task { await ask(id, message, line) }
        running[id] = task
        // What follows belongs to the session this opens.
        if message.method == "initialize" { await task.value }
    }

    private func isModern(_ message: JSONRPCMessage) -> Bool {
        message.params?["_meta"]?[MCPServer.protocolVersionKey] != nil
    }

    private func ask(_ id: JSONValue, _ message: JSONRPCMessage, _ line: Data) async {
        defer { running[id] = nil }
        var isAnswered = false
        do {
            let (response, body) = try await send(.post, message, line)
            if message.method == "initialize" {
                session = HTTPTypes.HTTPField.Name(StreamableHTTPExchange.sessionField).flatMap {
                    response.headerFields[$0]
                }
            }
            for try await answer in Self.messages(response, body) {
                guard let read = try? JSONDecoder().decode(JSONValue.self, from: answer) else { continue }
                if message.method == "initialize", let version = read["result"]?["protocolVersion"]?.stringValue {
                    self.version = version
                    listen()
                }
                if read["method"] == nil {
                    // An error from before the message was read has no id.
                    guard read["id"] == id || read["id"] == nil || read["id"] == .null else { continue }
                    isAnswered = true
                    if read["id"] == id {
                        await program.send(answer)
                    } else if let error = read["error"] {
                        await write(["jsonrpc": "2.0", "id": id, "error": error])
                    }
                } else {
                    await program.send(answer)
                }
            }
            guard !isAnswered, !Task.isCancelled else { return }
            await fail(id, Self.reason(response.status.code, mac))
        } catch {
            guard !isAnswered, !Task.isCancelled else { return }
            await door.lost()
            await fail(
                id,
                "The connection to \(mac) ended before the answer came. Look whether it took effect before you ask again."
            )
        }
    }

    private static func reason(_ status: Int, _ mac: String) -> String {
        switch status {
        case 401: "\(mac) doesn't know this Mac any more. Pair the two again."
        case 404: "The session on \(mac) ended. Start `osmates mcp --mac` again."
        case 429, 503: "\(mac) is busy. Try again in a moment."
        case 200..<300: "\(mac) sent no answer."
        default: "\(mac) refused the request with status \(status)."
        }
    }

    private func fail(_ id: JSONValue, _ reason: String) async {
        await write(JSONRPCMessage.error(JSONRPCError(code: Self.internalError, message: reason), id: id))
    }

    private func write(_ message: JSONValue) async {
        if let line = StdioTransport.encoded(message) { await program.send(line) }
    }

    // What the server says on its own to an older client. A stream that ends is opened again.
    private func listen() {
        listening?.cancel()
        listening = Task {
            var pause = Duration.seconds(1)
            while !Task.isCancelled {
                if let (response, body) = try? await send(.get, nil, nil) {
                    guard response.status.code == 200 else { return }
                    pause = .seconds(1)
                    do {
                        for try await message in Self.messages(response, body) { await program.send(message) }
                    } catch {}
                }
                try? await Task.sleep(for: pause)
                pause = min(pause * 2, .seconds(30))
            }
        }
    }

    private func send(
        _ method: HTTPRequest.Method, _ message: JSONRPCMessage?, _ line: Data?
    ) async throws -> (HTTPResponse, HTTPBody?) {
        var fields: HTTPFields = [.userAgent: agent, .osmatesAgent: field]
        fields[.accept] =
            method == .get ? "text/event-stream" : method == .post ? "application/json, text/event-stream" : nil
        if line != nil { fields[.contentType] = "application/json" }
        for (name, value) in own(message) {
            guard let name = HTTPTypes.HTTPField.Name(name) else { continue }
            fields[name] = value
        }
        let reached = try await door.open()
        guard let url = reached.url else { throw MacFailure.unreachable }
        return try await reached.transport.send(
            HTTPRequest(method: method, scheme: nil, authority: nil, path: Self.path, headerFields: fields),
            body: line.map { HTTPBody($0) }, baseURL: url, operationID: "mcp")
    }

    private func own(_ message: JSONRPCMessage?) -> [(String, String)] {
        if let modern = message?.params?["_meta"]?[MCPServer.protocolVersionKey]?.stringValue {
            var fields = [(StreamableHTTPExchange.versionField, modern)]
            if let method = message?.method {
                fields.append((StreamableHTTPExchange.methodField, method))
                if let name = StreamableHTTPExchange.name(of: method, message?.params) {
                    fields.append((StreamableHTTPExchange.nameField, StreamableHTTPExchange.encodedName(name)))
                }
            }
            return fields
        }
        guard message?.method != "initialize" else { return [] }
        return [
            session.map { (StreamableHTTPExchange.sessionField, $0) },
            version.map { (StreamableHTTPExchange.versionField, $0) },
        ].compactMap(\.self)
    }

    // One message as JSON, or each event of a stream.
    static func messages(_ response: HTTPResponse, _ body: HTTPBody?) -> AsyncThrowingStream<Data, any Error> {
        let type = response.headerFields[.contentType]?.split(separator: ";").first?.lowercased()
        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    if let body, type == "text/event-stream" {
                        for try await event in body.asDecodedServerSentEvents() {
                            if let data = event.data { continuation.yield(Data(data.utf8)) }
                        }
                    } else if let body {
                        let data = try await Data(collecting: body, upTo: longestAnswer)
                        if type == "application/json", !data.isEmpty { continuation.yield(data) }
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}

// The end of `osmates mcp --mac`: standard input's lines out and the answers in, unread.
public struct AgentLines: Sendable {
    private let channel: any LineChannel

    public static let longest = AgentRelay.longestAnswer + 1

    public init(_ channel: any LineChannel) {
        self.channel = channel
    }

    // Throws why the Mac isn't reached, before a line was read. False when the connection ended before the input.
    public func run(
        input: AsyncStream<Data>, output: @escaping @Sendable (Data) -> Void
    ) async throws(MacFailure) -> Bool {
        defer { channel.close() }
        var answers = channel.lines.makeAsyncIterator()
        switch await answers.next().flatMap({ RelayLine.decode(RelayReply.self, $0) }) {
        case .reached: break
        case .failed(let failure): throw failure
        default: throw .unreachable
        }
        let pumping = Task { [channel] in
            for await line in input {
                guard await channel.send(line) else { return false }
            }
            guard !Task.isCancelled else { return false }
            channel.finishWriting()
            return true
        }
        while let line = await answers.next() { output(line) }
        pumping.cancel()
        return await pumping.value
    }
}
