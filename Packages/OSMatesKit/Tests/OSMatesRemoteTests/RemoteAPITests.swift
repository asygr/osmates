import Foundation
import HTTPTypes
import Hummingbird
import NIOCore
import NIOEmbedded
import OSMatesDomain
import OSMatesRemoteAPI
import OSMatesRemoteProtocol
import Testing

@testable import OSMatesRemote

// Each operation of the document, whether this Mac has it yet or not, and the places the listener gives out.
@Suite(.timeLimit(.minutes(1))) struct RemoteAPITests {
    static let key = DeviceTLSKey.random()
    static let phone = device(key)

    static func device(
        _ key: DeviceTLSKey, kind: PairedDevice.Kind = .iPhone
    ) -> DeviceListenerState.Device {
        .init(id: key.id, fingerprint: key.fingerprint, kind: kind)
    }

    struct Operation {
        var id: String
        var method: HTTPTypes.HTTPRequest.Method
        var path: String
        var takesFile = false
    }

    static func operations() throws -> [Operation] {
        let document = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "OSMatesRemoteAPI/openapi.yaml")
        var found: [Operation] = []
        var (path, method, isRequest) = ("", "", false)
        for line in try String(contentsOf: document, encoding: .utf8).split(separator: "\n") {
            if let match = line.wholeMatch(of: #/  (/[^:]*):/#) {
                path = String(match.output.1)
            } else if let match = line.wholeMatch(of: #/    (get|post|put|patch|delete):/#) {
                method = match.output.1.uppercased()
            } else if let match = line.wholeMatch(of: #/      operationId: (\w+)/#) {
                found.append(
                    Operation(
                        id: String(match.output.1), method: try #require(.init(method)),
                        path: path.replacing(#/\{[^}]*\}/#, with: "x1")))
            } else if line == "      requestBody:" || line == "      responses:" {
                isRequest = line == "      requestBody:"
            } else if isRequest, line.contains("application/octet-stream") {
                found[found.count - 1].takesFile = true
            }
        }
        return found
    }

    static func respond(
        _ api: RemoteAPI, _ method: HTTPTypes.HTTPRequest.Method, _ path: String, as device: DeviceListenerState.Device?
    ) async throws -> (status: Int, code: String?) {
        var head = HTTPTypes.HTTPRequest(method: method, scheme: "https", authority: "studio", path: path)
        head.headerFields[.contentType] = "application/json"
        let response = try await api.respond(
            to: Request(head: head, body: RequestBody(buffer: ByteBuffer(string: "{}"))),
            from: { RemoteCaller(key: key, device: device, address: "192.168.1.30") }, on: NIOAsyncTestingChannel())
        let writer = Collector()
        try await response.body.write(writer)
        guard !writer.text.isEmpty else { return (response.status.code, nil) }
        let problem = try JSONSerialization.jsonObject(with: Data(writer.text.utf8)) as? [String: Any]
        return (response.status.code, problem?["code"] as? String)
    }

    final class Collector: ResponseBodyWriter {
        private(set) var text = ""

        func write(_ buffer: ByteBuffer) async throws { text += String(buffer: buffer) }
        func finish(_ trailingHeaders: HTTPFields?) async throws {}
    }

    @Test func everyOperationAnswersEveryCaller() async throws {
        let operations = try Self.operations()
        #expect(Set(operations.map(\.id)) == Set(OperationRule.all.keys))
        let time = Shared(ContinuousClock.now)
        let api = try RemoteAPI(service: FixedCalls(), rates: RemoteRequestRates(clock: { time.withLock { $0 } }))
        for operation in operations {
            let rule = try #require(OperationRule.all[operation.id])
            for device in [
                nil, Self.phone, Self.device(Self.key, kind: .appleWatch), Self.device(Self.key, kind: .mac),
            ] {
                let caller = RemoteCaller(key: Self.key, device: device, address: "")
                let kind = caller.kind
                time.withLock { $0 += .seconds(1) }
                let (status, code) = try await Self.respond(api, operation.method, operation.path, as: device)
                let name = "\(operation.id) \(kind): \(status) \(code ?? "")"
                if !rule.allows(kind) || !caller.reaches(rule) {
                    #expect(
                        device == nil && caller.reaches(rule)
                            ? status == 401 && code == "deviceNotPaired"
                            : status == 404 && code == "callerNotAllowed",
                        "\(name)")
                } else if operation.id == "getHello" {
                    #expect(status == 200, "\(name)")
                } else if device != nil, rule.needsKey(operation.method) {
                    #expect(status == 400 && ["idempotencyKeyMissing", "badToken"].contains(code), "\(name)")
                } else if device != nil, rule.risk == .confirm || operation.method != .get, !rule.allows(.anyone) {
                    // osmatesd says no before anything of it runs.
                    #expect(status == 409 && code == "turnedOff" || code == "badToken", "\(name)")
                } else if operation.id == "openSocket" {
                    #expect(status == 404 && code == "noSuchTicket", "\(name)")
                } else {
                    // One whose empty body can't be read gets no further.
                    #expect(
                        status == 404 && ["noSuchOperation", "noSuchPairing"].contains(code)
                            || status == 400 && code == "invalidRequest" || status == 409 && code == "turnedOff"
                            || status == 204, "\(name)")
                }
            }
        }
    }

    @Test(arguments: ["/", "/v1", "/v2/mac", "/hello/x", "/mcp"]) func anotherPathIsNoOperation(_ path: String)
        async throws
    {
        let answer = try await Self.respond(try RemoteAPI(service: FixedCalls()), .get, path, as: Self.phone)
        #expect(answer.status == 404 && answer.code == "noSuchOperation")
    }

    @Test(arguments: [
        "/v1/machines/m1/files", "/v1/machines/m1/files?folder=documents&name",
        "/v1/machines/m1/files?folder=documents&other&name=a",
    ]) func aQueryThatCannotBeReadIsTheClients(_ path: String) async throws {
        let answer = try await Self.respond(try RemoteAPI(service: FixedCalls()), .get, path, as: Self.phone)
        #expect(answer.status == 400 && answer.code == "invalidRequest")
    }

    @Test func onlyAnUploadsBodyHasNoLongestLength() throws {
        let operations = try Self.operations()
        #expect(operations.contains { $0.takesFile })
        for operation in operations {
            #expect(
                (BodyLimit.longest(of: "application/octet-stream", for: operation.id) == nil) == operation.takesFile,
                "\(operation.id)")
            #expect(BodyLimit.longest(of: "application/json", for: operation.id) != nil)
        }
    }

    @Test func anOperationWithoutARuleIsRefused() async throws {
        let answer = try await Self.respond(
            try RemoteAPI(
                service: FixedCalls(), operations: RemoteOperations(service: FixedCalls()), rules: [:]), .get, "/hello",
            as: Self.phone)
        #expect(answer.status == 500 && answer.code == "internalError")
    }

    @Test func aDeviceMayBurstAndThenGets50ASecond() throws {
        let time = Shared(ContinuousClock.now)
        let rates = RemoteRequestRates(clock: { time.withLock { $0 } })
        #expect((0..<130).count { _ in rates.admit(Self.phone.id) } == 100)
        time.withLock { $0 += .seconds(1) }
        #expect((0..<130).count { _ in rates.admit(Self.phone.id) } == 50)
        time.withLock { $0 += .seconds(60) }
        #expect((0..<130).count { _ in rates.admit(Self.phone.id) } == 100)
        #expect((0..<30).count { _ in rates.admit(nil) } == 20, "strangers count apart")
    }

    @Test func aDeviceHas16RequestsUnderWay() {
        let rates = RemoteRequestRates()
        #expect((0..<20).count { _ in rates.enter(Self.phone.id) } == 16)
        #expect(rates.enter(DeviceTLSKey.random().id), "another device has its own")
        rates.leave(Self.phone.id)
        #expect(rates.enter(Self.phone.id) && !rates.enter(Self.phone.id))
    }

    @Test(arguments: [
        ("OSMates/1.2 (iPhone18,1; iOS 27.3)", "1.2", "iOS 27.3"),
        ("OSMates/0.9.0-beta.1 (Watch7,5; watchOS 27.0.1)", "0.9.0-beta.1", "watchOS 27.0.1"),
    ]) func theAppsVersionsAreRead(_ text: String, _ app: String, _ system: String) throws {
        let agent = try #require(UserAgentField(text))
        #expect(agent.app == app && agent.system == system)
    }

    @Test(arguments: [
        "", "curl/8.9", "OSMates/1.2", "OSMates/ (iPhone18,1; iOS 27.3)", "OSMates/1.2 (iPhone18,1; iOS 27.3) more",
        "OSMates/1.2 (iPhone18,1; <b>iOS 27.3)", "OSMates/1.2 (\(String(repeating: "a", count: 200)); iOS 27.3)",
    ]) func anotherProgramsNameIsNotKept(_ text: String) {
        #expect(UserAgentField(text) == nil)
    }

    // MARK: - Places

    static func connections(
        _ limits: RemoteConnections.Limits = RemoteConnections.Limits(),
        _ admission: RemoteAdmission = RemoteAdmission()
    ) -> RemoteConnections {
        RemoteConnections(admission, limits: limits, now: { .now })
    }

    static func watched(_ count: Int) -> (channels: [NIOAsyncTestingChannel], closed: Shared<[Int]>) {
        let channels = (0..<count).map { _ in NIOAsyncTestingChannel() }
        let closed = Shared<[Int]>([])
        for (index, channel) in channels.enumerated() {
            channel.closeFuture.whenComplete { _ in closed.withLock { $0.append(index) } }
        }
        return (channels, closed)
    }

    @Test func theOldestHandshakeMakesRoomButNoConnectionWhoseKeyIsKnown() async throws {
        var admission = RemoteAdmission()
        admission.devices = [Self.key.fingerprint: Self.phone]
        let connections = Self.connections(
            RemoteConnections.Limits(handshakes: 3, handshakesPerAddress: 2), admission)
        let (channels, closed) = Self.watched(6)
        connections.open(channels[0], from: "a")
        #expect(connections.identify(channels[0], as: Self.key))
        for channel in channels[1...3] { connections.open(channel, from: "a") }
        try await channels[1].closeFuture.get()
        connections.open(channels[4], from: "b")
        #expect(closed.withLock { $0 } == [1], "two of one address")
        connections.open(channels[5], from: "c")
        try await channels[2].closeFuture.get()
        #expect(closed.withLock { $0 } == [1, 2] && connections.count == 4, "three in all")
        #expect(!connections.identify(channels[1], as: Self.key), "one that made room is gone")
    }

    @Test func theOldestStrangerMakesRoomButNotOneThatPairs() async throws {
        var admission = RemoteAdmission()
        admission.windowUntil = .now.addingTimeInterval(60)
        admission.pairing = DeviceListenerState.Pairing(
            fingerprint: Self.key.fingerprint, expiresAt: .now.addingTimeInterval(60))
        let connections = Self.connections(RemoteConnections.Limits(strangers: 3, strangersPerAddress: 2), admission)
        let (channels, closed) = Self.watched(5)
        let other = DeviceTLSKey.random()
        for (channel, (address, key)) in zip(
            channels, [("a", Self.key), ("a", other), ("a", other), ("b", other), ("c", other)])
        {
            connections.open(channel, from: address)
            #expect(connections.identify(channel, as: key))
        }
        try await channels[1].closeFuture.get()
        try await channels[2].closeFuture.get()
        #expect(connections.count == 3 && connections.caller(on: channels[0])?.key == Self.key)
        #expect(closed.withLock { $0.sorted() } == [1, 2], "two of one address, then three in all")
    }

    @Test func noStrangerGetsInWhilePairingsHoldEveryPlace() {
        let phone = DeviceTLSKey.random()
        var admission = RemoteAdmission()
        admission.devices = [phone.fingerprint: Self.device(phone)]
        admission.windowUntil = .now.addingTimeInterval(60)
        admission.pairing = DeviceListenerState.Pairing(
            fingerprint: Self.key.fingerprint, expiresAt: .now.addingTimeInterval(60))
        let connections = Self.connections(RemoteConnections.Limits(strangers: 1), admission)
        func enters(_ key: DeviceTLSKey) -> Bool {
            let channel = NIOAsyncTestingChannel()
            connections.open(channel, from: "a")
            return connections.identify(channel, as: key)
        }
        #expect(enters(Self.key))
        #expect(!enters(.random()))
        #expect(enters(phone), "a paired device has a place of its own")
    }

    @Test func pairedDevicesHavePlacesOfTheirOwn() {
        let other = DeviceTLSKey.random()
        var admission = RemoteAdmission()
        admission.devices = [Self.key.fingerprint: Self.phone, other.fingerprint: Self.device(other)]
        let connections = Self.connections(RemoteConnections.Limits(devices: 3, perDevice: 2, strangers: 1), admission)
        func enters(_ key: DeviceTLSKey) -> Bool {
            let channel = NIOAsyncTestingChannel()
            connections.open(channel, from: "a")
            guard connections.identify(channel, as: key) else {
                connections.close(channel)
                return false
            }
            return true
        }
        #expect(enters(Self.key) && enters(Self.key))
        #expect(!enters(Self.key), "its share")
        #expect(enters(other))
        #expect(!enters(other), "all of them")
        #expect(connections.count == 3)
    }

    // Between the verify block and the end of the handshake.
    @Test func aKeyRemovedDuringItsHandshakeStaysOut() {
        var admission = RemoteAdmission()
        admission.devices = [Self.key.fingerprint: Self.phone]
        let connections = Self.connections(RemoteConnections.Limits(), admission)
        let channel = NIOAsyncTestingChannel()
        connections.open(channel, from: "a")
        #expect(connections.admits(Self.key.fingerprint))
        connections.update { $0.devices = [:] }
        #expect(!connections.identify(channel, as: Self.key) && connections.caller(on: channel) == nil)
    }
}
