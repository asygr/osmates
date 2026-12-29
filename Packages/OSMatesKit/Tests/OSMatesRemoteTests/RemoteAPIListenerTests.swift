import Crypto
import Darwin
import Foundation
import Network
import OSMatesApplication
import OSMatesDomain
import OSMatesExpectations
import OSMatesRemoteAPI
import OSMatesTesting
import Security
import Synchronization
import Testing
import X509

@testable import OSMatesRemote

// The remote API's listener over real sockets, with keys in memory (docs/remote-protocol.md sections 1, 3 and 11).
@Suite(.timeLimit(.minutes(1))) struct RemoteAPIListenerTests {
    let studio: DeviceIdentity
    let phone: DeviceIdentity
    let stranger: DeviceIdentity

    init() throws {
        studio = try DeviceIdentity.inMemory()
        phone = try DeviceIdentity.inMemory()
        stranger = try DeviceIdentity.inMemory()
    }

    func state(
        paired: [DeviceIdentity] = [], removed: [DeviceIdentity] = [], window: Date? = nil,
        pairing: DeviceListenerState.Pairing? = nil, machineNetworks: [IPRange] = [], macID: String? = "mac"
    ) -> RemoteHelperState {
        RemoteHelperState(
            sequence: 1, settings: RemoteSettings(network: true), machineNetworks: machineNetworks,
            api: DeviceListenerState(
                macID: macID, devices: paired.map(Self.device), removed: removed.map(\.fingerprint),
                windowUntil: window,
                pairing: pairing))
    }

    func listen(
        _ state: RemoteHelperState, limits: RemoteAPIListener.Limits = RemoteAPIListener.Limits(),
        service: any DeviceCallService = FixedCalls(),
        operations: some APIProtocol = RemoteOperations(service: FixedCalls()),
        rates: RemoteRequestRates = RemoteRequestRates(),
        admits: @escaping @Sendable (DevicePeer, DevicePeerFilter) -> Bool = { peer, filter in filter.admits(peer) },
        now: @escaping @Sendable () -> Date = { .now }
    ) async throws -> RemoteAPIListener {
        try await RemoteAPIListener(
            port: 0, identity: studio, state: state, service: service,
            api: RemoteAPI(service: service, operations: operations, rates: rates),
            admits: admits, limits: limits, now: now)
    }

    static func device(_ identity: DeviceIdentity) -> DeviceListenerState.Device {
        .init(
            id: DeviceTLSKey(spki: identity.spki)!.id, fingerprint: identity.fingerprint, kind: .iPhone)
    }

    static var soon: Date { .now.addingTimeInterval(300) }

    @Test func smallWritesDoNotWaitForTheAnswerToEarlierOnes() throws {
        let parameters = RemoteAPIListener.parameters(NWProtocolTLS.Options())
        let tcp = try #require(parameters.defaultProtocolStack.transportProtocol as? NWProtocolTCP.Options)
        #expect(tcp.noDelay)
    }

    // MARK: - Before TLS

    enum Way: String, CaseIterable {
        case ipv4 = "127.0.0.1"
        case linkLocal = "fe80::1"
        case mapped = "::ffff:127.0.0.1"
    }

    // A plain socket, since Network.framework makes an IPv4 connection of a mapped address.
    static func connect(_ way: Way, _ port: Int) throws -> Int32 {
        let isIPv4 = way == .ipv4
        let descriptor = socket(isIPv4 ? AF_INET : AF_INET6, SOCK_STREAM, 0)
        var on: Int32 = 1
        setsockopt(descriptor, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        let result: Int32
        if isIPv4 {
            var address = sockaddr_in()
            address.sin_family = sa_family_t(AF_INET)
            address.sin_port = in_port_t(port).bigEndian
            inet_pton(AF_INET, way.rawValue, &address.sin_addr)
            result = withUnsafePointer(to: &address) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    Darwin.connect(descriptor, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
        } else {
            var off: Int32 = 0
            setsockopt(descriptor, IPPROTO_IPV6, IPV6_V6ONLY, &off, socklen_t(MemoryLayout<Int32>.size))
            var address = sockaddr_in6()
            address.sin6_family = sa_family_t(AF_INET6)
            address.sin6_port = in_port_t(port).bigEndian
            address.sin6_scope_id = way == .linkLocal ? if_nametoindex("lo0") : 0
            inet_pton(AF_INET6, way.rawValue, &address.sin6_addr)
            result = withUnsafePointer(to: &address) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    Darwin.connect(descriptor, $0, socklen_t(MemoryLayout<sockaddr_in6>.size))
                }
            }
        }
        guard result == 0 else {
            let code = errno
            Darwin.close(descriptor)
            throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
        }
        _ = fcntl(descriptor, F_SETFL, fcntl(descriptor, F_GETFL) | O_NONBLOCK)
        return descriptor
    }

    // The first bytes a client's TLS sends.
    static func clientHello() async throws -> Data {
        let server = try LoopbackPeer.listening()
        let options = NWProtocolTLS.Options()
        sec_protocol_options_set_min_tls_protocol_version(options.securityProtocolOptions, .TLSv13)
        let connection = NWConnection(
            host: "127.0.0.1", port: try #require(NWEndpoint.Port(rawValue: server.port)),
            using: NWParameters(tls: options, tcp: NWProtocolTCP.Options()))
        connection.start(queue: .global())
        defer { connection.cancel() }
        return try await server.accept().read()
    }

    // Loopback stands for a machine's network: the first bytes of a handshake get an answer from everyone else.
    @Test(arguments: Way.allCases) func aMachineNetworksPeerGetsNoByteOfTheHandshake(_ way: Way) async throws {
        let hello = try await Self.clientHello()
        let seen = Mutex<[DevicePeer]>([])
        let listener = try await listen(
            state(paired: [phone]),
            admits: { peer, filter in
                seen.withLock { $0.append(peer) }
                return filter.admits(peer)
            })

        let welcome = try Self.connect(way, listener.port)
        defer { Darwin.close(welcome) }
        let guest = LoopbackPeer(borrowing: welcome)
        try await guest.write(hello)
        let answer = try? await guest.read(within: .seconds(30))
        #expect(answer?.first == 0x16, "TLS answers, with a ServerHello: \(answer?.count ?? -1) bytes")

        listener.update(
            state(paired: [phone], machineNetworks: [IPRange("127.0.0.0/8")!, IPRange("fe80::/64")!]))
        let refused = try Self.connect(way, listener.port)
        defer { Darwin.close(refused) }
        let machine = LoopbackPeer(borrowing: refused)
        // The close can come before the write.
        try? await machine.write(hello)
        #expect(await machine.readAll().isEmpty)
        #expect(seen.withLock { $0.count } == 2 && listener.connections.count == 1, "the first alone")
        let peer = try #require(seen.withLock { $0.last })
        #expect(peer.interface == "lo0" && peer.local != nil)
        #expect(peer.remoteScope == (way == .linkLocal ? "lo0" : nil))
        await listener.close()
    }

    // MARK: - Who finishes the handshake

    @Test func aPairedKeyGetsInAndAStrangerDoesNot() async throws {
        let listener = try await listen(state(paired: [phone]))
        let hello = try #require(try await RemoteAPIClient(listener.port, as: phone).get("/hello"))
        #expect(hello.status == 200 && hello.isPaired == true)
        #expect(hello.fields["content-type"]?.hasPrefix("application/json") == true && hello.fields["date"] != nil)
        #expect(try await RemoteAPIClient(listener.port, as: stranger).isRefusedByTLS())
        await listener.close()
    }

    @Test func aRemovedKeyGetsInAndIsToldThatItIsRemoved() async throws {
        let listener = try await listen(state(removed: [phone]))
        let client = RemoteAPIClient(listener.port, as: phone)
        #expect(try await client.get("/hello")?.isPaired == false)
        let mac = try #require(try await client.get("/v1/mac"))
        #expect(mac.status == 401 && mac.problem == "deviceNotPaired")
        #expect(mac.fields["www-authenticate"] == #"OSMates error="deviceNotPaired""#)
        #expect(mac.fields["content-type"] == "application/problem+json")
        #expect(try await RemoteAPIClient(listener.port, as: stranger).isRefusedByTLS())
        await listener.close()
    }

    @Test func removingADeviceClosesItsConnectionAndTheNextIsToldWhy() async throws {
        let listener = try await listen(state(paired: [phone]))
        let client = RemoteAPIClient(listener.port, as: phone)
        #expect(try await client.get("/v1/nothing")?.problem == "noSuchOperation")
        listener.update(state(removed: [phone]))
        try await client.end()
        #expect(try await RemoteAPIClient(listener.port, as: phone).get("/v1/mac")?.status == 401)
        await listener.close()
    }

    @Test func everyoneGetsInWhileAWindowIsOpen() async throws {
        let listener = try await listen(state(paired: [phone], window: Self.soon))
        let visitor = RemoteAPIClient(listener.port, as: stranger)
        #expect(try await visitor.get("/hello")?.isPaired == false)
        #expect(try await visitor.get("/v1/mac")?.problem == "deviceNotPaired")
        let paired = RemoteAPIClient(listener.port, as: phone)
        #expect(try await paired.get("/hello")?.isPaired == true)

        listener.update(state(paired: [phone]))
        try await visitor.end()
        #expect(try await RemoteAPIClient(listener.port, as: stranger).isRefusedByTLS())
        #expect(try await paired.get("/hello")?.isPaired == true, "a paired device's connection stays")
        await listener.close()
    }

    @Test func aKeyThatPairsInTheWindowKeepsItsConnection() async throws {
        let listener = try await listen(state(window: Self.soon))
        let client = RemoteAPIClient(listener.port, as: phone)
        #expect(try await client.get("/hello")?.isPaired == false)
        listener.update(state(paired: [phone]))
        #expect(try await client.get("/hello")?.isPaired == true)
        await listener.close()
    }

    @Test func aWindowThatRanOutAdmitsNobodyBeforeTheNextState() async throws {
        let time = Mutex(Date.now)
        let listener = try await listen(state(window: Self.soon), now: { time.withLock { $0 } })
        #expect(try await RemoteAPIClient(listener.port, as: stranger).get("/hello") != nil)
        time.withLock { $0 += 301 }
        #expect(try await RemoteAPIClient(listener.port, as: stranger).isRefusedByTLS())
        await listener.close()
    }

    @Test func aKeysOwnPairingAdmitsItAloneUntilItExpires() async throws {
        let time = Mutex(Date.now)
        let pairing = DeviceListenerState.Pairing(fingerprint: phone.fingerprint, expiresAt: Self.soon)
        let listener = try await listen(state(pairing: pairing), now: { time.withLock { $0 } })
        #expect(try await RemoteAPIClient(listener.port, as: phone).get("/hello")?.isPaired == false)
        #expect(try await RemoteAPIClient(listener.port, as: stranger).isRefusedByTLS())
        time.withLock { $0 += 301 }
        #expect(try await RemoteAPIClient(listener.port, as: phone).isRefusedByTLS())
        await listener.close()
    }

    @Test func aClientWithoutADevicesCertificateOrTLS13StaysOut() async throws {
        let listener = try await listen(state(window: Self.soon))
        let expired = try DeviceIdentity.inMemory(notValidAfter: .now.addingTimeInterval(-60))
        #expect(try await RemoteAPIClient(listener.port, as: expired).isRefusedByTLS())

        let older = DeviceTLS.client(phone)
        sec_protocol_options_set_min_tls_protocol_version(older.securityProtocolOptions, .TLSv12)
        sec_protocol_options_set_max_tls_protocol_version(older.securityProtocolOptions, .TLSv12)
        #expect(try await RemoteAPIClient(listener.port, older).isRefusedByTLS())

        let unnamed = NWProtocolTLS.Options()
        sec_protocol_options_set_verify_block(
            unnamed.securityProtocolOptions, { _, _, complete in complete(true) }, .global())
        #expect(try await RemoteAPIClient(listener.port, unnamed).isRefusedByTLS())

        #expect(try await RemoteAPIClient(listener.port, as: phone).get("/hello") != nil, "the same with one")
        await listener.close()
    }

    // A resumed session shows the verify block no certificate, and a client can resume only with a ticket the listener
    // sent after the handshake. Network.framework's own client doesn't resume even with one, so the test looks for it on
    // the wire: every record after the client's certificate has to be the answer's.
    @Test func theListenerSendsNoTicketToResumeWith() async throws {
        let listener = try await listen(state(paired: [phone]))
        let front = try LoopbackPeer.listening()
        let client = RemoteAPIClient(Int(front.port), as: phone)
        let near = try await front.accept()
        let far = try await LoopbackPeer.connected(to: listener.port)
        let wire = Shared((sent: Data(), received: Data(), handshake: Int?.none))
        let up = Task {
            while let data = try? await near.read(), !data.isEmpty {
                wire.withLock { wire in
                    wire.sent += data
                    if wire.handshake == nil, !Self.encryptedRecords(wire.sent).isEmpty {
                        wire.handshake = wire.received.count
                    }
                }
                try await far.write(data)
            }
        }
        let down = Task {
            while let data = try? await far.read(), !data.isEmpty {
                wire.withLock { $0.received += data }
                try await near.write(data)
            }
        }
        #expect(try await client.get("/hello")?.status == 200)
        let (received, handshake) = wire.withLock { ($0.received, $0.handshake) }
        let records = Self.encryptedRecords(received.dropFirst(try #require(handshake)))
        // Each has its content's type and a tag of 16 bytes (RFC 8446 5.2).
        #expect(records.reduce(0) { $0 + $1 - 17 } == client.received, "\(records)")
        client.cancel()
        up.cancel()
        down.cancel()
        await listener.close()
    }

    // The lengths of the whole records of type application_data.
    static func encryptedRecords(_ data: Data) -> [Int] {
        var (rest, found) = (data[...], [Int]())
        while rest.count >= 5 {
            let header = Array(rest.prefix(5))
            let length = Int(header[3]) << 8 | Int(header[4])
            guard rest.count >= 5 + length else { break }
            if header[0] == 23 { found.append(length) }
            rest = rest.dropFirst(5 + length)
        }
        return found
    }

    @Test func aClientThatOffersHTTP2SpeaksHTTP11() async throws {
        let listener = try await listen(state(paired: [phone]))
        let options = DeviceTLS.client(phone)
        for name in ["h2", "http/1.1"] {
            sec_protocol_options_add_tls_application_protocol(options.securityProtocolOptions, name)
        }
        let client = RemoteAPIClient(listener.port, options)
        #expect(try await client.get("/hello")?.status == 200)
        #expect(client.applicationProtocol == "http/1.1")
        await listener.close()
    }

    // MARK: - Limits

    static var shortLimits: RemoteAPIListener.Limits {
        var limits = RemoteAPIListener.Limits()
        limits.connection.firstRequest = .seconds(4)
        return limits
    }

    // The bytes of a body that takes 6 seconds.
    static let slowBody = 60

    @Test func aConnectionWithoutAWholeRequestInTimeCloses() async throws {
        let listener = try await listen(state(paired: [phone]), limits: Self.shortLimits)
        let asking = try await Self.client(listener.port, as: phone)
        #expect(try await asking.get("/hello")?.status == 200)
        let silent = try await LoopbackPeer.connected(to: listener.port)
        let quiet = RemoteAPIClient(listener.port, as: phone)
        let half = RemoteAPIClient(listener.port, as: phone)
        half.send("GET /hello HTTP/1.1\r\nHost: studio\r\n")
        #expect(await silent.readUntilClosed().closed, "no TLS")
        try await quiet.end()
        #expect(try await half.answer() == nil)
        #expect(try await asking.get("/hello")?.status == 200, "one that asked stays")
        await listener.close()
    }

    @Test func anIdleConnectionCloses() async throws {
        var limits = RemoteAPIListener.Limits()
        limits.idle = .milliseconds(500)
        let listener = try await listen(state(paired: [phone]), limits: limits)
        let client = RemoteAPIClient(listener.port, as: phone)
        #expect(try await client.get("/hello")?.status == 200)
        try await client.end()
        try await eventually(timeout: .seconds(10)) { listener.connections.count == 0 }
        await listener.close()
    }

    // Reads an upload to its end.
    struct Receiving: UnimplementedOperations {
        let received: Shared<Int>

        func uploadFile(_ input: Operations.UploadFile.Input) async throws -> Operations.UploadFile.Output {
            switch input.body {
            case .binary(let body): for try await chunk in body { received.withLock { $0 += chunk.count } }
            }
            throw Unimplemented(operation: "uploadFile")
        }
    }

    static func upload(_ length: Int) -> String {
        "POST /v1/machines/m1/files?folder=documents&name=a HTTP/1.1\r\nHost: studio\r\n"
            + "Idempotency-Key: \"2f9c1d3e-5b7a-4c8d-9e0f-1a2b3c4d5e6f\"\r\n"
            + "Content-Type: application/octet-stream\r\nContent-Length: \(length)\r\n\r\n"
    }

    // A client whose TLS took less than a second of the time to the first request's end. A busy Mac takes longer than
    // all of it, and the listener rightly closes such a connection, so the next one tries.
    static func client(_ port: Int, as identity: DeviceIdentity) async throws -> RemoteAPIClient {
        while true {
            let start = ContinuousClock.now
            let client = RemoteAPIClient(port, as: identity)
            if try await client.isReady(), ContinuousClock.now - start < .seconds(1) { return client }
            client.cancel()
        }
    }

    // A request's head and a byte of its body every 100 ms, until `count` went or the connection ended; gives how many
    // went.
    static func trickle(_ count: Int, after head: String, to client: RemoteAPIClient) async throws -> Int {
        client.send(head)
        var sent = 0
        while sent < count, !client.hasEnded {
            client.send("a")
            sent += 1
            try await Task.sleep(for: .milliseconds(100))
        }
        return sent
    }

    // Reads an upload until it stops.
    struct Stopping: UnimplementedOperations {
        func uploadFile(_ input: Operations.UploadFile.Input) async throws -> Operations.UploadFile.Output {
            if case .binary(let body) = input.body {
                for try await _ in body.failing(after: .milliseconds(200)) {}
            }
            throw Unimplemented(operation: "uploadFile")
        }
    }

    @Test func anUploadThatStopsIsToldSoAndEnds() async throws {
        let listener = try await listen(
            state(paired: [phone]), service: FixedCalls(admission: .run(UUID())), operations: Stopping())
        let client = RemoteAPIClient(listener.port, as: phone)
        client.send(Self.upload(1000) + "a")
        let answer = try #require(try await client.answer())
        #expect(answer.status == 409 && answer.problem == "uploadStopped" && answer.fields["connection"] == "close")
        try await client.end()
        await listener.close()
    }

    @Test func anUploadHasTheTimeItsBytesTake() async throws {
        let received = Shared(0)
        let listener = try await listen(
            state(paired: [phone]), limits: Self.shortLimits, service: FixedCalls(admission: .run(UUID())),
            operations: Receiving(received: received))
        let client = try await Self.client(listener.port, as: phone)
        #expect(try await Self.trickle(Self.slowBody, after: Self.upload(Self.slowBody), to: client) == Self.slowBody)
        #expect(try await client.answer()?.problem == "noSuchOperation")
        #expect(received.withLock { $0 } == Self.slowBody)
        #expect(try await client.get("/hello")?.problem == "noSuchOperation", "the connection stays")
        await listener.close()
    }

    // Answers with the length of what came.
    struct Counting: DeviceMCPEndpoint {
        func respond(
            to head: HTTPHead, body: Data, peer: String, of client: AgentClient, on mac: RemoteDeviceID
        ) async -> HTTPReply { .answer(HTTPAnswer(status: 200, body: Data("\(body.count)".utf8))) }
        func keep(open: Set<RemoteSessionID>, detached: [RemoteDetachedSession], sequence: UInt64) async {}
        func sweep() async {}
        func drain() async -> [RemoteDetachedSession] { [] }
        func closeAll() async {}
    }

    @Test func anAgentsMessageHasTheTimeASlowNetworkTakes() async throws {
        var state = state(paired: [phone])
        state.api.devices = state.api.devices.map { .init(id: $0.id, fingerprint: $0.fingerprint, kind: .mac) }
        let listener = try await RemoteAPIListener(
            port: 0, identity: studio, state: state, service: FixedCalls(),
            api: RemoteAPI(
                service: FixedCalls(), operations: RemoteOperations(service: FixedCalls()), agents: Counting()),
            limits: Self.shortLimits)
        let client = try await Self.client(listener.port, as: phone)
        let head =
            "POST /mcp HTTP/1.1\r\nHost: studio\r\nOSMates-Agent: \(try RemoteAgentsTests.agent())\r\n"
            + "Content-Type: application/json\r\nContent-Length: \(Self.slowBody)\r\n\r\n"
        #expect(try await Self.trickle(Self.slowBody, after: head, to: client) == Self.slowBody)
        #expect(try await client.answer()?.status == 200)
        await listener.close()
    }

    @Test(arguments: ["application/json", "application/octet-stream"])
    func aSlowBodyThatIsNoUploadsClosesInTime(_ type: String) async throws {
        let listener = try await listen(state(window: Self.soon), limits: Self.shortLimits)
        let client = try await Self.client(listener.port, as: stranger)
        let head =
            "POST /v1/pairings HTTP/1.1\r\nHost: studio\r\nContent-Type: \(type)\r\nContent-Length: 1000\r\n\r\n"
        #expect(try await Self.trickle(100, after: head, to: client) > 0)
        try #require(client.hasEnded)
        #expect(try await client.answer() == nil)
        await listener.close()
    }

    @Test func aRemovedKeysUploadHasNoTimeOfItsOwn() async throws {
        let received = Shared(0)
        let listener = try await listen(
            state(removed: [phone]), limits: Self.shortLimits, operations: Receiving(received: received))
        let client = try await Self.client(listener.port, as: phone)
        #expect(try await Self.trickle(100, after: Self.upload(1000), to: client) > 0)
        #expect(try await client.answer()?.problem == "deviceNotPaired")
        #expect(client.hasEnded && received.withLock { $0 } == 0)
        await listener.close()
    }

    @Test func aPhoneOpensAllItsConnectionsAtOnceBesideSilentStrangers() async throws {
        let listener = try await listen(state(paired: [phone]))
        var silent: [LoopbackPeer] = []
        for _ in 0..<8 { silent.append(try await LoopbackPeer.connected(to: listener.port)) }
        try await eventually(timeout: .seconds(10)) { listener.connections.count == 8 }
        let clients = (0..<8).map { _ in RemoteAPIClient(listener.port, as: phone) }
        for client in clients { client.send("GET /hello HTTP/1.1\r\nHost: studio\r\n\r\n") }
        for client in clients { #expect(try await client.answer()?.isPaired == true) }
        #expect(listener.connections.count == 16)
        await listener.close()
    }

    @Test func strangersThatHoldEveryPlaceDoNotKeepAPhoneOut() async throws {
        let listener = try await listen(state(paired: [phone]))
        var held: [LoopbackPeer] = []
        for _ in 0..<17 { held.append(try await LoopbackPeer.connected(to: listener.port)) }
        #expect(await held[0].readUntilClosed().closed, "the oldest makes room")
        #expect(try await RemoteAPIClient(listener.port, as: phone).get("/hello")?.isPaired == true)
        #expect(listener.connections.count <= 17)
        await listener.close()
    }

    @Test func anUnknownKeysFifthConnectionClosesItsOldest() async throws {
        let listener = try await listen(state(paired: [phone], window: Self.soon))
        var clients: [RemoteAPIClient] = []
        for _ in 0..<5 {
            clients.append(RemoteAPIClient(listener.port, as: stranger))
            #expect(try await clients.last?.get("/hello")?.isPaired == false)
        }
        try await clients[0].end()
        #expect(clients.dropFirst().allSatisfy { !$0.hasEnded } && listener.connections.count == 4)
        #expect(try await RemoteAPIClient(listener.port, as: phone).get("/hello")?.isPaired == true)
        await listener.close()
    }

    @Test func aDeviceHasItsShareOfConnections() async throws {
        var limits = RemoteAPIListener.Limits()
        limits.connections.perDevice = 2
        let listener = try await listen(state(paired: [phone]), limits: limits)
        let clients = [RemoteAPIClient(listener.port, as: phone), RemoteAPIClient(listener.port, as: phone)]
        for client in clients { #expect(try await client.get("/hello")?.status == 200) }
        #expect(try await RemoteAPIClient(listener.port, as: phone).get("/hello") == nil)
        clients[0].cancel()
        try await eventually(timeout: .seconds(10)) { listener.connections.count == 1 }
        #expect(try await RemoteAPIClient(listener.port, as: phone).get("/hello")?.status == 200)
        await listener.close()
    }

    @Test func whatIsTooLargeOrUnreadableGetsAProblemAndTheConnectionCloses() async throws {
        let listener = try await listen(state(window: Self.soon))
        let long = String(repeating: "a", count: 17 * 1024)
        let body = String(repeating: " ", count: 17 * 1024)
        let requests: [(String, Int, String)] = [
            ("GET /hello HTTP/1.1\r\nHost: studio\r\nX-Long: \(long)\r\n\r\n", 431, "tooLarge"),
            ("GET /hello\r\n\r\n", 400, "invalidRequest"),
            (
                "POST /v1/pairings HTTP/1.1\r\nHost: studio\r\nContent-Type: application/json\r\n"
                    + "Content-Length: \(body.count)\r\n\r\n\(body)", 413, "tooLarge"
            ),
            (
                "POST /v1/pairings HTTP/1.1\r\nHost: studio\r\nContent-Type: application/json\r\n"
                    + "Transfer-Encoding: chunked\r\n\r\n\(String(body.count, radix: 16))\r\n\(body)\r\n0\r\n\r\n",
                413, "tooLarge"
            ),
        ]
        for (request, status, problem) in requests {
            let client = RemoteAPIClient(listener.port, as: stranger)
            client.send(request)
            let answer = try #require(try await client.answer(), "\(request.prefix(80))")
            #expect(answer.status == status && answer.problem == problem, "\(request.prefix(80))")
            #expect(answer.fields["connection"] == "close")
            try await client.end()
        }
        await listener.close()
    }

    @Test func requestsOfUnknownKeysCountTogether() async throws {
        let start = ContinuousClock.now
        let listener = try await listen(
            state(paired: [phone], window: Self.soon), rates: RemoteRequestRates(clock: { start }))
        let clients = [RemoteAPIClient(listener.port, as: stranger), RemoteAPIClient(listener.port, as: stranger)]
        var answers: [RemoteAPIClient.Answer] = []
        for client in clients {
            client.send(String(repeating: "GET /hello HTTP/1.1\r\nHost: studio\r\n\r\n", count: 15))
        }
        for client in clients {
            for _ in 0..<15 { answers.append(try #require(try await client.answer())) }
        }
        let refused = answers.filter { $0.status == 429 }
        #expect(refused.count == 10 && answers.count { $0.status == 200 } == 20)
        #expect(refused.allSatisfy { $0.problem == "tooManyRequests" && $0.fields["retry-after"] == "1" })
        #expect(try await RemoteAPIClient(listener.port, as: phone).get("/hello")?.status == 200)
        await listener.close()
    }

    // MARK: - What osmatesd hears

    // An osmatesd that started since says no ID, and knows neither the listener nor who is connected.
    @Test func aNewOsmatesdIsToldOnceMoreWhatServesAndWhoIsConnected() async throws {
        let service = FixedCalls()
        let listener = try await listen(state(paired: [phone]), service: service)
        let client = RemoteAPIClient(listener.port, as: phone)
        #expect(try await client.get("/hello")?.isPaired == true)
        func reports() -> [DeviceCall] {
            service.calls.withLock { calls in
                calls.filter {
                    switch $0 {
                    case .serving, .connected, .disconnected: true
                    default: false
                    }
                }
            }
        }
        try await eventually(timeout: .seconds(10)) { reports().count == 2 }
        let first = reports()
        guard case .serving(let report) = first[0], case .connected(let id, let device, _) = first[1] else {
            Issue.record("\(first)")
            return
        }
        #expect(report.port == listener.port && device == Self.device(phone).id)

        listener.update(state(paired: [phone], macID: nil))
        try await eventually(timeout: .seconds(10)) { reports().count == 4 }
        #expect(Array(reports().suffix(2)) == first, "the connection keeps its ID")
        listener.update(state(paired: [phone]))
        #expect(try await client.get("/hello")?.isPaired == true)
        await listener.close()
        #expect(reports().dropFirst(4) == [.disconnected(id)])
    }

    // MARK: - Ends

    struct Waiting: UnimplementedOperations {
        let entered: AsyncStream<Bool>.Continuation

        func getHello(_ input: Operations.GetHello.Input) async throws -> Operations.GetHello.Output {
            entered.yield(true)
            do { try await Task.sleep(for: .seconds(600)) } catch {
                entered.yield(false)
                throw error
            }
            return .ok(.init(body: .json(.init(apiVersions: [1], isPaired: false))))
        }
    }

    @Test(arguments: [true, false]) func anAnswerThatWaitsEndsWithItsClientOrTheListener(_ clientLeaves: Bool)
        async throws
    {
        let (stream, entered) = AsyncStream.makeStream(of: Bool.self)
        var waiting = stream.makeAsyncIterator()
        let listener = try await listen(state(paired: [phone]), operations: Waiting(entered: entered))
        let client = RemoteAPIClient(listener.port, as: phone)
        client.send("GET /hello HTTP/1.1\r\nHost: studio\r\n\r\n")
        #expect(await waiting.next() == true)
        if clientLeaves { client.cancel() } else { await listener.close() }
        #expect(await waiting.next() == false)
        if clientLeaves { await listener.close() }
    }

    struct Working: UnimplementedOperations {
        let entered: AsyncStream<Void>.Continuation
        let released: AsyncStream<Void>
        let isCancelled: AsyncStream<Bool>.Continuation

        func removeDevice(_ input: Operations.RemoveDevice.Input) async throws -> Operations.RemoveDevice.Output {
            entered.yield()
            for await _ in released { break }
            isCancelled.yield(Task.isCancelled)
            return .noContent
        }
    }

    // The device asks again and gets what was done.
    @Test func aChangeGoesOnWhenItsClientLeaves() async throws {
        let (entered, enter) = AsyncStream.makeStream(of: Void.self)
        let (released, release) = AsyncStream.makeStream(of: Void.self)
        let (ended, end) = AsyncStream.makeStream(of: Bool.self)
        let service = FixedCalls(admission: .run(UUID()))
        let listener = try await listen(
            state(paired: [phone]), service: service,
            operations: Working(entered: enter, released: released, isCancelled: end))
        let client = RemoteAPIClient(listener.port, as: phone)
        client.send("DELETE /v1/devices/self HTTP/1.1\r\nHost: studio\r\n\r\n")
        for await _ in entered { break }
        client.cancel()
        while !service.calls.withLock({ $0.contains { if case .disconnected = $0 { true } else { false } } }) {
            try await Task.sleep(for: .milliseconds(5))
        }
        release.yield()
        for await isCancelled in ended {
            #expect(!isCancelled)
            break
        }
        while !service.calls.withLock({
            $0.contains { if case .end(_, .answered(status: 204, nil)) = $0 { true } else { false } }
        }) { try await Task.sleep(for: .milliseconds(5)) }
        await listener.close()
    }

    @Test func aTakenPortFails() async throws {
        let holder = try LoopbackPeer(.ipv4, address: .any)
        try holder.bind(0)
        try holder.listen()
        await #expect(throws: (any Error).self) {
            _ = try await RemoteAPIListener(
                port: holder.port, identity: studio, state: state(), service: FixedCalls(),
                api: RemoteAPI(service: FixedCalls()))
        }
    }
}
