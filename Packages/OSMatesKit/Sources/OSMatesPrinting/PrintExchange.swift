import Foundation
import OSMatesApplication
import OSMatesDomain
import OSMatesHTTP

// One connection from the guest: an HTTP/1.1 request with IPP in it, its answer, and the end (RFC 8010 3.4, RFC 9112).
struct PrintExchange: Sendable {
    let connection: any HostStream
    let printer: MacPrinter
    let timing: MacPrinter.Timing

    init(_ connection: any HostStream, printer: MacPrinter, timing: MacPrinter.Timing) {
        self.connection = connection
        self.printer = printer
        self.timing = timing
    }

    private struct Refused: Error {
        var status: Int
        var reason: String
        var allow: String?
    }

    func run() async {
        var body = RequestBody()
        do {
            let answer = try await answer(&body)
            try await send(200, "OK", type: "application/ipp", answer.encoded())
        } catch let refused as Refused {
            try? await send(refused.status, refused.reason, type: nil, [], allow: refused.allow)
        } catch let refusal as HTTPRefusal {
            guard refusal.kind != .http2Preface else { return connection.close(reset: true) }
            try? await send(refusal.status, "Refused", type: nil, [])
        } catch {
            return connection.close(reset: true)
        }
        await sayGoodbye()
    }

    // MARK: - The request

    private func answer(_ body: inout RequestBody) async throws -> IPPMessage {
        let (head, framing) = try await within(timing.head) { try await self.head(&body.held) }
        try check(head)
        body.start(framing)
        if head.texts(of: "Expect").contains(where: { $0.lowercased() == "100-continue" }) {
            try await connection.write(Data("HTTP/1.1 100 Continue\r\n\r\n".utf8))
        }
        let (message, start) = try await within(timing.attributes) { try await self.message(&body) }
        switch await printer.begin(message) {
        case .answer(let answer):
            return answer
        case .document(let job):
            var piece: [UInt8]? = start
            do {
                while let bytes = piece {
                    if !bytes.isEmpty, let refusal = await printer.take(bytes, for: job, of: message) { return refusal }
                    piece = try await within(timing.progress) { try await body.next(from: self.connection) }
                }
            } catch {
                await printer.loseDocument(of: job)
                throw error
            }
            return await printer.finish(job, message)
        }
    }

    private func head(_ held: inout [UInt8]) async throws -> (ProxyRequestHead, BodyFraming) {
        while true {
            if !held.isEmpty, let (head, framing, consumed) = try HTTPMessageReader.requestHead(held[...]) {
                held.removeFirst(consumed)
                return (head, framing)
            }
            guard let data = try await connection.read(upTo: RequestBody.piece) else { throw ConnectionLost() }
            held.append(contentsOf: data)
        }
    }

    private func check(_ head: ProxyRequestHead) throws {
        // A page in the guest's browser reaches the address too, and a rebound name would make it its own.
        let host = head.texts(of: "Host")
        guard host == [GuestPrinterAddress.host] || host == ["\(GuestPrinterAddress.host):\(GuestPrinterAddress.port)"]
        else { throw Refused(status: 421, reason: "Misdirected Request") }
        guard head.target == GuestPrinterAddress.path || head.target.hasPrefix(GuestPrinterAddress.path + "/") else {
            throw Refused(status: 404, reason: "Not Found")
        }
        guard head.method == "POST" else { throw Refused(status: 405, reason: "Method Not Allowed", allow: "POST") }
        let type = head.texts(of: "Content-Type").map { $0.lowercased() }
        guard type == ["application/ipp"] else { throw Refused(status: 415, reason: "Unsupported Media Type") }
        guard head.texts(of: "Content-Encoding").isEmpty else {
            throw Refused(status: 415, reason: "Unsupported Media Type")
        }
    }

    private func message(_ body: inout RequestBody) async throws -> (IPPMessage, [UInt8]) {
        var decoder = IPPDecoder()
        while let bytes = try await body.next(from: connection) {
            do {
                if let (message, rest) = try decoder.feed(bytes[...]) { return (message, rest) }
            } catch IPPRefusal.tooLarge {
                throw Refused(status: 413, reason: "Content Too Large")
            } catch {
                throw Refused(status: 400, reason: "Bad Request")
            }
        }
        throw Refused(status: 400, reason: "Bad Request")
    }

    // MARK: - The answer

    private func send(_ status: Int, _ reason: String, type: String?, _ content: [UInt8], allow: String? = nil)
        async throws
    {
        var head = "HTTP/1.1 \(status) \(reason)\r\n"
        if let type { head += "Content-Type: \(type)\r\n" }
        if let allow { head += "Allow: \(allow)\r\n" }
        head += "Cache-Control: no-cache\r\nContent-Length: \(content.count)\r\nConnection: close\r\n\r\n"
        try await within(timing.farewell) {
            try await self.connection.write(Data(head.utf8) + Data(content))
        }
    }

    // The guest reads the answer and closes. What it still sends of a refused document is let go, up to a bound.
    private func sayGoodbye() async {
        await connection.finishWriting()
        do {
            try await within(timing.farewell) {
                var left = PrintLimits.drained
                while left > 0, let data = try await self.connection.read(upTo: RequestBody.piece) {
                    left -= data.count
                }
            }
            connection.close(reset: false)
        } catch {
            connection.close(reset: true)
        }
    }

    // A read has no limit of its own: the connection is closed under it.
    private func within<Result>(_ limit: Duration, _ body: () async throws -> Result) async throws -> Result {
        let timer = Task { [timing, connection] in
            guard (try? await timing.clock.sleep(for: limit)) != nil else { return }
            connection.close(reset: true)
        }
        defer { timer.cancel() }
        return try await body()
    }
}

extension ProxyRequestHead {
    fileprivate func texts(of name: String) -> [String] {
        indices(of: name).map { String(decoding: fields[$0].value, as: UTF8.self) }
    }
}

// The guest ended the connection before its request was whole.
struct ConnectionLost: Error {}

// A request's body as it comes, whichever way HTTP marks its end.
struct RequestBody: Sendable {
    static let piece = 256 * 1024

    var held: [UInt8] = []
    private var left: UInt64 = 0
    private var chunks: ChunkedDecoder?

    init() {}

    mutating func start(_ framing: BodyFraming) {
        switch framing {
        case .none, .close: left = 0
        case .length(let length): left = length
        case .chunked: chunks = ChunkedDecoder()
        }
    }

    // Nil at the end of the body; it throws when the connection ends first.
    mutating func next(from connection: any HostStream) async throws -> [UInt8]? {
        while true {
            if chunks != nil {
                if let bytes = try takeChunks() { return bytes }
                if chunks?.isDone == true { return nil }
            } else {
                guard left > 0 else { return nil }
                if !held.isEmpty {
                    let taken = Array(held.prefix(Int(min(left, UInt64(held.count)))))
                    held.removeFirst(taken.count)
                    left -= UInt64(taken.count)
                    return taken
                }
            }
            guard let data = try await connection.read(upTo: Self.piece) else { throw ConnectionLost() }
            held.append(contentsOf: data)
        }
    }

    private mutating func takeChunks() throws(HTTPRefusal) -> [UInt8]? {
        guard !held.isEmpty, let (events, rest) = try chunks?.feed(held[...]) else { return nil }
        held = Array(rest)
        var bytes: [UInt8] = []
        for case .data(let data) in events { bytes += data }
        return bytes.isEmpty ? nil : bytes
    }
}
