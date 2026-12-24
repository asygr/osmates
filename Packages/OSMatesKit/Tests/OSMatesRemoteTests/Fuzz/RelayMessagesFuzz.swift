import Foundation
import HTTPTypes
import OSMatesTesting

@testable import OSMatesMacClient

// What osmates-remoted and the app say to each other about another Mac. The first byte says which of them reads the
// rest, a line of JSON or a screen's frame (ADR-0103, ADR-0279).
enum RelayMessagesFuzz {
    static let target = FuzzTarget(
        name: "relay-messages", maximumSize: 4096, words: [0, 99, 100, 999, 1000, 4000, 4001],
        tokens: [
            #"{"send":{"_0":1,"_1":"#, #"{"cancel":{"_0":"#, #"{"head":{"_0":1,"status":"#, #""fields":["#,
            #"{"name":""#, #"","value":""#, #""path":"/v1/"#, "/../", "%2e%2e/", "\\r\\n", "OSMates-Agent", "Host",
            #""method":""#, #""body":""#, "-1", "99999",
        ].map { Array($0.utf8) } + (UInt8(0x51)...0x54).map { [$0, 0, 0, 0] },
        seeds: seeds
    ) { bytes in _ = reads(bytes) }

    static let seeds: [FuzzSeed] = {
        let fields = [RelayField(name: "accept", value: "application/json")]
        let get = HTTPRequest(
            method: .get, scheme: nil, authority: nil, path: "/v1/machines?limit=2",
            headerFields: HTTPFields(fields))
        let calls: [(String, RelayCall)] = [
            ("send", .send(1, RelayRequest(get, body: Data("{}".utf8)))), ("cancel", .cancel(1)),
        ]
        let replies: [(String, RelayReply)] = [
            ("reached", .reached(.init(host: "studio.local", kind: .localName))), ("failed", .failed(.unreachable)),
            ("head", .head(1, status: 200, fields: fields)), ("part", .part(1, Data([1, 2, 3]))), ("end", .end(1)),
            ("broken", .broken(1, .endedAfterKey)),
        ]
        let pairings: [(String, PairingRelay)] = [("digits", .digits("123456")), ("not-paired", .failed(.refused))]
        let frames: [(String, ScreenRelayMessage)] = [
            ("message", .message(Data([1, 2, 3]))), ("ping", .ping(7)), ("pong", .pong(7)), ("closed", .end(4000)),
        ]
        return calls.map { FuzzSeed($0, [0] + RelayLine.encode($1)) }
            + replies.map { FuzzSeed($0, [1] + RelayLine.encode($1)) }
            + pairings.map { FuzzSeed($0, [2] + RelayLine.encode($1)) }
            + frames.map { FuzzSeed($0, [3] + $1.encoded) }
    }()

    // Whether it was taken.
    static func reads(_ bytes: some Collection<UInt8>) -> Bool {
        guard let kind = bytes.first else { return false }
        let data = Data(bytes.dropFirst())
        switch kind % 4 {
        case 0:
            guard let call = again(RelayCall.self, data) else { return false }
            if case .send(_, let sent) = call, let request = sent.request { check(request) }
        case 1:
            guard let reply = again(RelayReply.self, data) else { return false }
            if case .head(_, let status, let fields) = reply { _ = HTTPResponse(status: status, fields: fields) }
        case 2: return again(PairingRelay.self, data) != nil
        default:
            guard let message = ScreenRelayMessage(data) else { return false }
            guard ScreenRelayMessage(message.encoded) == message else {
                fatalError("relay-messages: a frame that doesn't write back as itself")
            }
        }
        return true
    }

    private static func again<Value: Codable & Equatable>(_ type: Value.Type, _ line: Data) -> Value? {
        guard let value = RelayLine.decode(type, line) else { return nil }
        guard RelayLine.decode(type, RelayLine.encode(value)) == value else {
            fatalError("relay-messages: a line that doesn't write back as itself")
        }
        return value
    }

    private static func check(_ request: HTTPRequest) {
        guard request.path?.hasPrefix(RelayRequest.prefix) == true,
            !request.headerFields.contains(where: { RelayRequest.refused.contains($0.name.canonicalName) })
        else { fatalError("relay-messages: a request osmates-remoted doesn't send") }
        // As the path is made into a URL.
        guard let url = URL(string: "https://studio.local:7331" + (request.path ?? "")) else { return }
        guard url.host() == "studio.local", url.standardized.path().hasPrefix("/v1") else {
            fatalError("relay-messages: a path out of the document's")
        }
    }
}
