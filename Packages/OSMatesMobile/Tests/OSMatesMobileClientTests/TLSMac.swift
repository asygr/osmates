import CryptoKit
import Foundation
import HTTPTypes
import Network
import OSMatesFakeMac
import OSMatesMobileClient
import OSMatesMobileDevice
import OSMatesMobileDomain
import OSMatesMobileKeys
import OSMatesRemoteAPI
import OSMatesRemoteProtocol
import OSMatesScreenViewer
import OpenAPIRuntime
import Synchronization

// The fake Mac behind a real TLS 1.3 listener on this Mac's loopback, which asks for a certificate as a Mac does.
final class TLSMac: Sendable {
    let mac: FakeMac
    private let listener: Mutex<NWListener>
    private let arrival: AsyncStream<NWConnection>.Continuation
    private let connections = Mutex<[NWConnection]>([])
    private let tasks = Mutex<[Task<Void, Never>]>([])
    let port: Int

    var desk: PairingDesk { mac.api.desk }
    var address: MacAddress { MacAddress(host: "127.0.0.1", port: port) }
    var pin: KeyPin { KeyPin(desk.tlsKey.publicKey) }

    init(contents: FakeContents = .init(), rules: [String: OperationRule] = OperationRule.all) async throws {
        let mac = try FakeMac(caller: nil, contents: contents, rules: rules)
        self.mac = mac
        let (arrivals, arrival) = AsyncStream.makeStream(of: NWConnection.self)
        self.arrival = arrival
        let (listener, port) = try await Self.listen(on: .any, with: mac.api.desk.tlsKey, for: mac.api.desk, arrival)
        self.listener = Mutex(listener)
        self.port = port
        let serving = Task { [weak self] in
            for await connection in arrivals { self?.accept(connection) }
        }
        tasks.withLock { $0.append(serving) }
    }

    // Another key answers at the same address from now on.
    func change(to key: P256.Signing.PrivateKey) async throws {
        guard let port = NWEndpoint.Port(rawValue: UInt16(port)) else { throw URLError(.badURL) }
        let old = listener.withLock { $0 }
        let (states, state) = AsyncStream.makeStream(of: NWListener.State.self)
        old.stateUpdateHandler = { state.yield($0) }
        old.cancel()
        for await state in states { if case .cancelled = state { break } }
        cut()
        let (new, _) = try await Self.listen(on: port, with: key, for: desk, arrival)
        listener.withLock { $0 = new }
    }

    private static func listen(
        on port: NWEndpoint.Port, with key: P256.Signing.PrivateKey, for desk: PairingDesk,
        _ arrival: AsyncStream<NWConnection>.Continuation
    ) async throws -> (NWListener, Int) {
        let key = SecKeyCreateWithData(
            key.x963Representation as CFData,
            [kSecAttrKeyType: kSecAttrKeyTypeECSECPrimeRandom, kSecAttrKeyClass: kSecAttrKeyClassPrivate]
                as CFDictionary, nil)
        guard let key, let identity = sec_identity_create(try TLSIdentity(key: key).identity) else {
            throw KeyFailure.unavailable
        }
        let tls = NWProtocolTLS.Options()
        let options = tls.securityProtocolOptions
        sec_protocol_options_set_local_identity(options, identity)
        sec_protocol_options_set_min_tls_protocol_version(options, .TLSv13)
        sec_protocol_options_set_peer_authentication_required(options, true)
        sec_protocol_options_set_verify_block(
            options,
            { _, trust, complete in
                let trust = sec_trust_copy_ref(trust).takeRetainedValue()
                let certificate = (SecTrustCopyCertificateChain(trust) as? [SecCertificate])?.first
                complete(certificate.flatMap(TLSIdentity.publicKey).map(desk.admits) == true)
            }, .global())
        let parameters = NWParameters(tls: tls)
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: port)
        parameters.allowLocalEndpointReuse = true
        let listener = try NWListener(using: parameters)
        let (ready, isReady) = AsyncStream.makeStream(of: Int?.self)
        listener.stateUpdateHandler = { state in
            switch state {
            case .ready: isReady.yield(listener.port.map { Int($0.rawValue) })
            case .failed, .cancelled: isReady.finish()
            default: break
            }
        }
        listener.newConnectionHandler = { arrival.yield($0) }
        listener.start(queue: .global())
        var iterator = ready.makeAsyncIterator()
        guard let port = await iterator.next() ?? nil else { throw URLError(.cannotConnectToHost) }
        return (listener, port)
    }

    deinit { stop() }

    // Ends every connection and answers no new one.
    func stop() {
        listener.withLock { $0.cancel() }
        for task in tasks.withLock({ $0 }) { task.cancel() }
        cut()
    }

    func cut() {
        let open = connections.withLock { connections in
            defer { connections = [] }
            return connections
        }
        for connection in open { connection.cancel() }
    }

    private func accept(_ connection: NWConnection) {
        connections.withLock { $0.append(connection) }
        let (states, state) = AsyncStream.makeStream(of: NWConnection.State.self)
        connection.stateUpdateHandler = { state.yield($0) }
        connection.start(queue: .global())
        let task = Task { [mac] in
            defer { connection.cancel() }
            for await state in states {
                switch state {
                case .ready:
                    try? await TLSRequests(connection: connection, mac: mac).serve()
                    return
                case .failed, .cancelled, .waiting: return
                default: continue
                }
            }
        }
        tasks.withLock { $0.append(task) }
    }
}

// HTTP/1.1 as far as URLSession needs it here.
private struct TLSRequests {
    let connection: NWConnection
    let mac: FakeMac

    func serve() async throws {
        guard let key = peerKey() else { return }
        var buffer = Data()
        while !Task.isCancelled {
            let blankLine = Data("\r\n\r\n".utf8)
            while buffer.range(of: blankLine) == nil { buffer += try await receive() }
            guard let range = buffer.range(of: blankLine) else { return }
            let head = String(decoding: buffer[..<range.lowerBound], as: UTF8.self)
            buffer = Data(buffer[range.upperBound...])
            var lines = head.components(separatedBy: "\r\n")
            let first = lines.removeFirst().split(separator: " ")
            guard first.count == 3, let method = HTTPRequest.Method(String(first[0])) else { return }
            var fields = HTTPFields()
            var host: String?
            for line in lines {
                let parts = line.split(separator: ":", maxSplits: 1)
                guard parts.count == 2, let name = HTTPField.Name(String(parts[0])) else { return }
                let value = parts[1].trimmingCharacters(in: .whitespaces)
                if name.canonicalName == "host" {
                    host = value
                } else {
                    fields.append(HTTPField(name: name, value: value))
                }
            }
            let length = fields[.contentLength].flatMap { Int($0) } ?? 0
            if fields[.upgrade]?.lowercased() == "websocket" {
                guard length == 0, let end = end(of: String(first[1]), for: key.thumbprint) else { return }
                return try await TLSSocket(connection: connection, end: end).serve(fields, buffer)
            }
            while buffer.count < length { buffer += try await receive() }
            let body = Data(buffer.prefix(length))
            buffer = Data(buffer.dropFirst(length))
            let request = HTTPRequest(
                method: method, scheme: "https", authority: host, path: String(first[1]), headerFields: fields)
            try await answer(request, body: body.isEmpty ? nil : HTTPBody(body), key: key)
        }
    }

    private func end(of path: String, for caller: String) -> TLSSocket.End? {
        if let screen = mac.api.screens.open(path, by: caller) {
            return .init(outgoing: screen.outgoing, take: { screen.take($0) }, close: { screen.end(nil) })
        }
        guard let terminal = mac.api.terminals.open(path, by: caller) else { return nil }
        return .init(outgoing: terminal.outgoing, take: { terminal.take($0) }, close: { terminal.end(nil) })
    }

    private func answer(_ request: HTTPRequest, body: HTTPBody?, key: P256.Signing.PublicKey) async throws {
        let id = key.thumbprint
        mac.transport.connect(
            as: Caller(
                id: id, kind: mac.api.desk.isPaired(id) ? .device : .anyone, tlsKey: key,
                confirmationKey: mac.api.desk.confirmationKey(of: id)))
        guard let url = URL(string: "https://localhost") else { return }
        let (response, body) = try await mac.transport.send(request, body: body, baseURL: url, operationID: "")
        var head = "HTTP/1.1 \(response.status.code) \(response.status.reasonPhrase)\r\n"
        for field in response.headerFields where field.name != .contentLength {
            head += "\(field.name.rawName): \(field.value)\r\n"
        }
        guard let body else {
            if response.status.code != 204, response.status.code != 304 { head += "Content-Length: 0\r\n" }
            return try await send(Data("\(head)\r\n".utf8))
        }
        if case .known(let length) = body.length {
            try await send(Data("\(head)Content-Length: \(length)\r\n\r\n".utf8))
            for try await chunk in body { try await send(Data(chunk)) }
            return
        }
        try await send(Data("\(head)Transfer-Encoding: chunked\r\n\r\n".utf8))
        for try await chunk in body {
            try await send(Data("\(String(chunk.count, radix: 16))\r\n".utf8) + Data(chunk) + Data("\r\n".utf8))
        }
        try await send(Data("0\r\n\r\n".utf8))
    }

    private func peerKey() -> P256.Signing.PublicKey? {
        guard let tls = connection.metadata(definition: NWProtocolTLS.definition) as? NWProtocolTLS.Metadata else {
            return nil
        }
        var key: P256.Signing.PublicKey?
        sec_protocol_metadata_access_peer_certificate_chain(tls.securityProtocolMetadata) { certificate in
            if key == nil {
                key = TLSIdentity.publicKey(of: sec_certificate_copy_ref(certificate).takeRetainedValue())
            }
        }
        return key
    }

    private func receive() async throws -> Data { try await connection.receive() }
    private func send(_ data: Data) async throws { try await connection.send(data) }
}

// RFC 6455 as far as URLSession needs it here.
private struct TLSSocket {
    struct End: Sendable {
        var outgoing: AsyncThrowingStream<Data, any Error>
        var take: @Sendable (Data) -> Void
        var close: @Sendable () -> Void
    }

    let connection: NWConnection
    let end: End

    func serve(_ fields: HTTPFields, _ rest: Data) async throws {
        guard let name = HTTPField.Name("Sec-WebSocket-Key"), let key = fields[name],
            let version = HTTPField.Name("Sec-WebSocket-Protocol"), let offered = fields[version]
        else { return }
        let accept = Data(Insecure.SHA1.hash(data: Data("\(key)258EAFA5-E914-47DA-95CA-C5AB0DC85B11".utf8)))
        try await connection.send(
            Data(
                """
                HTTP/1.1 101 Switching Protocols\r
                Upgrade: websocket\r
                Connection: Upgrade\r
                Sec-WebSocket-Accept: \(accept.base64EncodedString())\r
                Sec-WebSocket-Protocol: \(offered)\r
                \r

                """.utf8))
        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask { try await write() }
            group.addTask { try await read(rest) }
            defer {
                group.cancelAll()
                end.close()
                connection.cancel()
            }
            try await group.next()
        }
    }

    private func write() async throws {
        do {
            for try await message in end.outgoing { try await connection.send(Self.frame(0x2, message)) }
        } catch let end as ChannelEnd {
            guard let code = end.code?.rawValue else { return }
            try await connection.send(Self.frame(0x8, Data([UInt8(code >> 8), UInt8(code & 0xFF)])))
        }
    }

    private static func frame(_ type: UInt8, _ data: Data) -> Data {
        var head = Data([0x80 | type])
        switch data.count {
        case ..<126: head.append(UInt8(data.count))
        case ..<65_536: head += [126, UInt8(data.count >> 8), UInt8(data.count & 0xFF)]
        default: head += [127] + (0..<8).map { UInt8(truncatingIfNeeded: data.count >> (56 - 8 * $0)) }
        }
        return head + data
    }

    private func read(_ rest: Data) async throws {
        var buffer = [UInt8](rest)
        func take(_ count: Int) async throws -> [UInt8] {
            while buffer.count < count { buffer += try await connection.receive() }
            defer { buffer.removeFirst(count) }
            return Array(buffer.prefix(count))
        }
        while !Task.isCancelled {
            let head = try await take(2)
            var length = Int(head[1] & 0x7F)
            if length > 125 { length = try await take(length == 126 ? 2 : 8).reduce(0) { $0 << 8 | Int($1) } }
            let mask = try await take(4)
            let data = Data(try await take(length).enumerated().map { $1 ^ mask[$0 % 4] })
            switch head[0] & 0xF {
            case 0x2: end.take(data)
            case 0x9: try await connection.send(Self.frame(0xA, data))
            case 0x8: return
            default: break
            }
        }
    }
}

extension NWConnection {
    fileprivate func receive() async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            receive(minimumIncompleteLength: 1, maximumLength: 1 << 16) { data, _, _, error in
                if let data, !data.isEmpty {
                    continuation.resume(returning: data)
                } else {
                    continuation.resume(throwing: error ?? NWError.posix(.ECONNRESET))
                }
            }
        }
    }

    fileprivate func send(_ data: Data) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            send(
                content: data,
                completion: .contentProcessed { error in
                    if let error { continuation.resume(throwing: error) } else { continuation.resume() }
                })
        }
    }
}
