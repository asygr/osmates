import Foundation
import HTTPTypes
import OSMatesMobileDomain
import OSMatesRemoteProtocol

// What the app and osmates-remoted say on the socket of a connection to another Mac, a line of JSON each. The app has the
// document and the keys that sign, and osmates-remoted the key of the connection (ADR-0279).
enum RelayCall: Codable, Hashable, Sendable {
    case send(UInt64, RelayRequest)
    case cancel(UInt64)
}

enum RelayReply: Codable, Hashable, Sendable {
    case reached(MacAddress)
    case failed(MacFailure)
    case head(UInt64, status: Int, fields: [RelayField])
    case part(UInt64, Data)
    case end(UInt64)
    case broken(UInt64, MacFailure)
}

struct RelayField: Codable, Hashable, Sendable {
    var name: String
    var value: String
}

struct RelayRequest: Codable, Hashable, Sendable {
    var method: String
    var path: String
    var fields: [RelayField]
    var body: Data?

    // Agents reach a Mac through `osmates mcp --mac` alone, whose program osmatesd names.
    static let prefix = "/v1/"
    // Those of the connection are osmates-remoted's.
    static let refused: Set<String> = [
        "osmates-agent", "host", "connection", "content-length", "transfer-encoding", "cookie", "upgrade",
    ]

    init(_ request: HTTPRequest, body: Data?) {
        method = request.method.rawValue
        path = request.path ?? ""
        // The generated client counts the body, which osmates-remoted's connection does again.
        fields = [RelayField](request.headerFields).filter { $0.name.lowercased() != "content-length" }
        self.body = body
    }

    // Nil for what osmates-remoted doesn't send.
    var request: HTTPRequest? {
        guard let method = HTTPRequest.Method(method), path.hasPrefix(Self.prefix), staysBelow else {
            return nil
        }
        let headers = HTTPFields(fields)
        guard !headers.contains(where: { Self.refused.contains($0.name.canonicalName) }) else { return nil }
        return HTTPRequest(method: method, scheme: nil, authority: nil, path: path, headerFields: headers)
    }
}

extension RelayRequest {
    // However the dots are written, a URL is free to resolve them.
    private var staysBelow: Bool {
        !path.prefix { $0 != "?" }.split(separator: "/").contains { [".", ".."].contains($0.removingPercentEncoding) }
    }
}

extension [RelayField] {
    init(_ fields: HTTPFields) {
        self = fields.map { RelayField(name: $0.name.rawName, value: $0.value) }
    }
}

extension HTTPResponse {
    // Nil for a status that is none, which would end the app.
    init?(status: Int, fields: [RelayField]) {
        guard (100...999).contains(status) else { return nil }
        self.init(status: .init(code: status), headerFields: HTTPFields(fields))
    }
}

extension HTTPFields {
    init(_ fields: [RelayField]) {
        self.init()
        for field in fields {
            guard let name = HTTPTypes.HTTPField.Name(field.name) else { continue }
            append(HTTPTypes.HTTPField(name: name, value: field.value))
        }
    }
}

// From osmates-remoted while the two Macs pair.
enum PairingRelay: Codable, Hashable, Sendable {
    case digits(String)
    case allowed(OSMatesMobileDomain.PairedMac)
    case failed(PairingFailure)
}

enum RelayLine {
    // The text a clipboard takes, 16 MiB, in base64 with what is around it.
    static let longestCall = 24 << 20
    static let longestReply = 1 << 20
    static let partSize = 64 << 10

    static func encode(_ value: some Encodable) -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .withoutEscapingSlashes
        return (try? encoder.encode(value)) ?? Data()
    }

    static func decode<Value: Decodable>(_ type: Value.Type, _ line: Data) -> Value? {
        try? JSONDecoder().decode(type, from: line)
    }
}
