import Foundation
import Network
import OSMatesDomain
import OSMatesTesting
import Security
import Synchronization

@testable import OSMatesRemote

// One HTTP/1.1 connection to the remote API, a raw request at a time.
final class RemoteAPIClient: Sendable {
    struct Answer {
        var status: Int
        var fields: [String: String]
        var body: Data

        var problem: String? { (try? JSONSerialization.jsonObject(with: body) as? [String: Any])?["code"] as? String }
        var isPaired: Bool? {
            (try? JSONSerialization.jsonObject(with: body) as? [String: Any])?["isPaired"] as? Bool
        }
    }

    private struct State {
        var data = Data()
        var received = 0
        var isReady = false
        var hasEnded = false
        var isRefusedByTLS = false
    }

    private let connection: NWConnection
    private let state = Mutex(State())

    convenience init(_ port: Int, as identity: DeviceIdentity) {
        self.init(port, DeviceTLS.client(identity))
    }

    init(_ port: Int, _ options: NWProtocolTLS.Options) {
        connection = NWConnection(
            host: "127.0.0.1", port: NWEndpoint.Port(rawValue: UInt16(port)) ?? .any,
            using: NWParameters(tls: options, tcp: NWProtocolTCP.Options()))
        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .ready: self?.state.withLock { $0.isReady = true }
            case .failed(let error), .waiting(let error): self?.end(error)
            case .cancelled: self?.end(nil)
            default: break
            }
        }
        connection.start(queue: .global())
        read()
    }

    deinit {
        connection.cancel()
    }

    private func read() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) {
            [weak self] data, _, isComplete, error in
            guard let self else { return }
            state.withLock { state in
                state.data += data ?? Data()
                state.received += data?.count ?? 0
            }
            if isComplete || error != nil { end(error) } else { read() }
        }
    }

    private func end(_ error: NWError?) {
        state.withLock { state in
            if case .tls = error { state.isRefusedByTLS = true }
            state.hasEnded = true
        }
    }

    func send(_ text: String) {
        connection.send(content: Data(text.utf8), completion: .contentProcessed { _ in })
    }

    func get(_ path: String) async throws -> Answer? {
        send("GET \(path) HTTP/1.1\r\nHost: studio\r\n\r\n")
        return try await answer()
    }

    // Whether TLS came up, once it did or the connection ended.
    func isReady() async throws -> Bool {
        while true {
            let (isReady, hasEnded) = state.withLock { ($0.isReady, $0.hasEnded) }
            if isReady || hasEnded { return isReady }
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    // The next answer, or nil when the connection ended without one.
    func answer() async throws -> Answer? {
        while true {
            let (data, hasEnded) = state.withLock { ($0.data, $0.hasEnded) }
            if let (answer, length) = Self.answer(in: data) {
                state.withLock { $0.data = Data($0.data.dropFirst(length)) }
                return answer
            }
            if hasEnded { return nil }
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    func end() async throws {
        while !hasEnded { try await Task.sleep(for: .milliseconds(5)) }
    }

    // Whether the handshake refused this client, rather than a close after it. Only for one that sent nothing: what
    // the listener doesn't read can turn its alert into a reset.
    func isRefusedByTLS() async throws -> Bool {
        try await end()
        return state.withLock { $0.isRefusedByTLS }
    }

    var hasEnded: Bool { state.withLock { $0.hasEnded } }

    // The bytes that came so far, without TLS.
    var received: Int { state.withLock { $0.received } }

    var applicationProtocol: String? {
        guard
            let metadata = connection.metadata(definition: NWProtocolTLS.definition) as? NWProtocolTLS.Metadata,
            let name = sec_protocol_metadata_get_negotiated_protocol(metadata.securityProtocolMetadata)
        else { return nil }
        return String(cString: name)
    }

    func cancel() {
        connection.cancel()
    }

    static func answer(in data: Data) -> (Answer, Int)? {
        guard let end = data.firstRange(of: Data("\r\n\r\n".utf8)) else { return nil }
        let lines = String(decoding: data[..<end.lowerBound], as: UTF8.self).components(separatedBy: "\r\n")
        let words = lines[0].split(separator: " ")
        guard words.count >= 2, let status = Int(words[1]) else { return nil }
        let fields = Dictionary(
            lines.dropFirst().compactMap { line -> (String, String)? in
                guard let colon = line.firstIndex(of: ":") else { return nil }
                return (
                    line[..<colon].lowercased(), line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                )
            }
        ) { first, _ in first }
        let length = fields["content-length"].flatMap { Int($0) } ?? 0
        guard data.distance(from: end.upperBound, to: data.endIndex) >= length else { return nil }
        let last = data.index(end.upperBound, offsetBy: length)
        return (
            Answer(status: status, fields: fields, body: Data(data[end.upperBound..<last])),
            data.distance(from: data.startIndex, to: last)
        )
    }
}
