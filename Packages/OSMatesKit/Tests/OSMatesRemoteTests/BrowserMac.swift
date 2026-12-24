import CryptoKit
import Foundation
import HTTPTypes
import Hummingbird
import NIOCore
import NIOEmbedded
import OSMatesPlatform
import OSMatesRemoteProtocol
import OSMatesTesting
import Testing

@testable import OSMatesApplication
@testable import OSMatesDomain
@testable import OSMatesRemote

// A browser that answers WebAuthn as a platform authenticator does, in the JSON its toJSON() gives.
struct WebAuthenticator: Sendable {
    let key = P256.Signing.PrivateKey()
    let credential = Data((0..<16).map { UInt8($0) })
    var id = RemoteDeviceID("key-0123456789ab")!
    var count: UInt32 = 0

    var passkey: Passkey {
        Passkey(
            id: id, name: "iPhone", site: BrowserMac.name, credential: credential,
            publicKey: key.publicKey.derRepresentation, signCount: 0, addedAt: .now)
    }

    var tailnetPasskey: TailnetPasskey { TailnetPasskey(passkey) }

    private func client(_ type: String, _ options: [String: Any]) -> Data {
        let challenge = (options["publicKey"] as? [String: Any])?["challenge"] as? String ?? ""
        return Data(#"{"type":"\#(type)","challenge":"\#(challenge)","origin":"\#(BrowserMac.origin)"}"#.utf8)
    }

    private func data(attested: Bool) -> Data {
        var data = BrowserMac.name.rpIDHash
        data.append(attested ? 0x45 : 0x05)
        data.append(contentsOf: withUnsafeBytes(of: count.bigEndian) { Array($0) })
        if attested {
            data.append(Data(count: 16) + [0, UInt8(credential.count)] + credential + [0xA5])
        }
        return data
    }

    private func answer(_ options: [String: Any], _ response: [String: Data]) -> [String: Any] {
        let id = Base64URL.encode(credential)
        return [
            "ticket": options["ticket"] as? String ?? "",
            "credential": [
                "id": id, "rawId": id, "type": "public-key", "clientExtensionResults": [String: Any](),
                "response": response.mapValues(Base64URL.encode),
            ] as [String: Any],
        ]
    }

    func create(_ options: [String: Any], code: String) -> [String: Any] {
        let made = answer(
            options,
            [
                "clientDataJSON": client("webauthn.create", options), "authenticatorData": data(attested: true),
                "publicKey": key.publicKey.derRepresentation,
            ])
        return made.merging(["code": code, "name": "iPhone"]) { one, _ in one }
    }

    func get(_ options: [String: Any]) throws -> [String: Any] {
        let (client, data) = (client("webauthn.get", options), data(attested: false))
        let signature = try key.signature(for: data + Data(SHA256.hash(data: client))).derRepresentation
        return answer(options, ["clientDataJSON": client, "authenticatorData": data, "signature": signature])
    }
}

extension BrowserSessions {
    static func testing(
        limits: Limits = Limits(), now: @escaping @Sendable () -> Date = { .now }
    ) -> BrowserSessions {
        BrowserSessions(service: FixedCalls(), screens: FakeRemoteViewOpener(), limits: limits, now: now) {
            ViewSocket($0)
        }
    }
}

// The page's name with osmatesd's own decisions behind it, in this process.
struct BrowserMac {
    static let name = TailnetName("studio.tail1234.ts.net")!
    static let host = "studio.tail1234.ts.net:7332"
    static let origin = "https://studio.tail1234.ts.net:7332"

    // osmatesd as the helper reaches it.
    struct Daemon: DeviceCallService, DeviceScreenOpener {
        let world: ScreenWorld
        let calls: DeviceCalls

        init() {
            world = ScreenWorld([])
            calls = world.devices.calls
        }

        func answer(_ call: DeviceCall) async throws -> DeviceReply { try await calls.answer(call) }

        func openScreen(of machine: String, run: UUID) async throws -> FileHandle {
            try await world.openScreen(of: machine, run: run)
        }
    }

    let daemon = Daemon()
    let helper = FakePasskeyHelper()
    let sessions: BrowserSessions
    let site: BrowserSite
    var access: DeviceAccess { daemon.world.devices.access }

    init(
        authorizer: CloudAuthorizer? = nil, rates: RemoteRequestRates = RemoteRequestRates(),
        now: @escaping @Sendable () -> Date = { .now }
    ) throws {
        sessions = BrowserSessions(service: daemon, screens: daemon, now: now) { SocketPairs.screen($0) }
        site = try BrowserSite(
            Self.name, macName: "Studio", service: helper, calls: daemon, sessions: sessions, push: FakePushSigner(),
            authorizer: authorizer, rates: rates)
    }

    // osmatesd's list, as its next state brings it to the helper.
    func know(_ passkeys: [WebAuthenticator]) {
        access.passkeys(are: passkeys.map(\.passkey))
        sessions.follow(passkeys.map(\.tailnetPasskey), sequence: 1)
    }

    func browser(_ authenticator: WebAuthenticator? = nil) -> Browser {
        Browser(site: site, cookie: authenticator.map { sessions.open($0.id, from: "100.64.0.9").cookie })
    }

    struct Answer {
        var status: Int
        var fields: HTTPFields
        var body: Data

        var json: [String: Any] { (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] ?? [:] }
        var problem: String? { json["code"] as? String }
    }

    struct Browser {
        let site: BrowserSite
        var cookie: String?

        func request(
            _ method: HTTPRequest.Method, _ path: String, body: Data? = nil, host: String = BrowserMac.host,
            origin: String? = BrowserMac.origin, key: String? = nil
        ) -> Request {
            var head = HTTPRequest(method: method, scheme: "https", authority: host, path: path)
            head.headerFields[.origin] = origin
            head.headerFields[.contentType] = body.map { _ in "application/json" }
            head.headerFields[.cookie] = cookie.map { "theme=dark; __Host-osm=\($0)" }
            if let key, let name = HTTPField.Name("Idempotency-Key") { head.headerFields[name] = "\"\(key)\"" }
            return Request(head: head, body: RequestBody(buffer: ByteBuffer(bytes: body ?? Data())))
        }

        func send(_ request: Request) async throws -> Answer {
            let response = await site.respond(to: request, from: "100.64.0.9", on: NIOAsyncTestingChannel())
            let writer = Collector()
            try await response.body.write(writer)
            return Answer(status: response.status.code, fields: response.headers, body: writer.data)
        }

        mutating func send(
            _ method: HTTPRequest.Method, _ path: String, _ json: [String: Any]? = nil, key: String? = nil
        ) async throws -> Answer {
            let body = try json.map { try JSONSerialization.data(withJSONObject: $0, options: .sortedKeys) }
            let answer = try await send(request(method, path, body: body, key: key))
            if let set = answer.fields[.setCookie],
                let value = set.split(separator: ";").first?.split(separator: "=").last
            {
                cookie = String(value)
            }
            return answer
        }
    }

    private final class Collector: ResponseBodyWriter {
        private(set) var data = Data()

        func write(_ buffer: ByteBuffer) async throws { data.append(contentsOf: buffer.readableBytesView) }
        func finish(_ trailingHeaders: HTTPFields?) async throws {}
    }
}
