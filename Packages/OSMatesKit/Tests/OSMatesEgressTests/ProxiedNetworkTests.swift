import Foundation
import OSMatesApplication
import OSMatesDomain
import OSMatesExpectations
import OSMatesTesting
import Synchronization
import Testing

@testable import OSMatesEgress

// The filter in front of a network that goes out through a proxy (ADR-0301): its lookups and its relays' connections
// go to the program that has the network, and the Mac's resolver hears nothing.
@Suite(.timeLimit(.minutes(1))) struct ProxiedNetworkTests {
    // osmates-net's: DNS over TCP at the gateway, and a server behind the proxy for everything else.
    final class Program: Sendable {
        struct Opened: Equatable {
            var address: IPAddress
            var port: UInt16
        }

        private let opened = Mutex<[Opened]>([])
        private let asked = Mutex<[String]>([])
        let server = DivertedStreamsTests.Stream(port: 1)
        private let refused: UInt16?

        // No connection to `refused` opens.
        init(refusing refused: UInt16? = nil) { self.refused = refused }

        var connections: [Opened] { opened.withLock { $0 } }
        var questions: [String] { asked.withLock { $0 } }

        var network: ProxiedNetwork {
            ProxiedNetwork(names: IPRange(VPNCompatibleNetwork.proxiedNames)!) { [self] address, port in
                opened.withLock { $0.append(Opened(address: address, port: port)) }
                if port == refused { return nil }
                return port == 53 ? Resolver(asked: { name in self.asked.withLock { $0.append(name) } }) : server
            }
        }
    }

    // example.com is 198.18.0.5; no other name exists.
    final class Resolver: HostStream {
        let peer = HostPeer(address: IPAddress("192.168.65.1")!, port: 53)
        private let asked: @Sendable (String) -> Void
        private let answers: AsyncStream<Data>
        private let answer: AsyncStream<Data>.Continuation

        init(asked: @escaping @Sendable (String) -> Void) {
            self.asked = asked
            (answers, answer) = AsyncStream.makeStream()
        }

        func write(_ data: Data) async throws {
            let query = try DNSMessage.parse(Array(data.dropFirst(2)))
            let name = query.questions[0].name
            asked("\(name) \(query.questions[0].type)")
            let isKnown = name == "example.com" && query.questions[0].type == 1
            let reply = DNSMessage.answer(
                to: query, code: isKnown ? 0 : 3, records: isKnown ? [TestFrames.a(name, "198.18.0.5", ttl: 60)] : []
            ).encoded()
            // In two pieces, as TCP may.
            answer.yield(Data([0]))
            answer.yield(Data([UInt8(reply.count)] + reply))
        }

        func read(upTo count: Int) async throws -> Data? {
            for await data in answers { return data }
            return nil
        }

        func finishWriting() async {}
        func close(reset: Bool) { answer.finish() }
    }

    private static func network(_ program: Program) -> EgressFilter.Network {
        var network = TestFrames.network
        network.proxied = program.network
        return network
    }

    private static func allowlist() throws -> EgressPolicy {
        EgressPolicy(mode: .allowlist, rules: [try EgressRule("example.com")])
    }

    @Test func anAllowedNameIsAskedOfTheProgramAlone() async throws {
        let program = Program()
        let rig = FilterRig(policy: try Self.allowlist(), network: Self.network(program))
        rig.lease()
        let answer = try DNSMessage.parse(
            await rig.filter.answerGuestDNS(TestFrames.query("example.com"), overTCP: false))
        #expect(answer.answers.map(\.data) == [[198, 18, 0, 5]], "kept, though no address of the internet's")
        #expect(program.questions == ["example.com 1"])
        #expect(program.connections == [.init(address: IPAddress("192.168.65.1")!, port: 53)])
        #expect(rig.resolver.queries.isEmpty)
        let names = rig.filter.state.withLock {
            $0.names.names(for: TestFrames.address("198.18.0.5"), at: rig.clock.now)
        }
        #expect(names.map(\.text) == ["example.com"])
    }

    @Test func aRefusedNameIsAskedOfNoOne() async throws {
        let program = Program()
        let rig = FilterRig(policy: try Self.allowlist(), network: Self.network(program))
        rig.lease()
        let answer = try DNSMessage.parse(
            await rig.filter.answerGuestDNS(TestFrames.query("example.org"), overTCP: false))
        #expect(answer.responseCode == DNSMessage.ResponseCode.nameError)
        #expect(program.connections.isEmpty && rig.resolver.queries.isEmpty)
    }

    @Test(arguments: [EgressMode.open, .allowlist])
    func aLookupTheProgramDoesNotTakeFails(_ mode: EgressMode) async throws {
        let policy = mode == .open ? EgressPolicy.open : try Self.allowlist()
        let program = Program(refusing: 53)
        let rig = FilterRig(policy: policy, network: Self.network(program))
        rig.lease()
        let answer = try DNSMessage.parse(
            await rig.filter.answerGuestDNS(TestFrames.query("example.com"), overTCP: false))
        #expect(answer.responseCode == DNSMessage.ResponseCode.serverFailure)
        #expect(program.connections.count == 1 && rig.resolver.queries.isEmpty)
    }

    // A request on port 80 is checked against the program's DNS, and the server's side opens through the program or not
    // at all.
    @Test(arguments: [false, true]) func aRelaysConnectionGoesThroughTheProgram(isRefused: Bool) async throws {
        let program = Program(refusing: isRefused ? 80 : nil)
        let rig = FilterRig(policy: try Self.allowlist(), network: Self.network(program))
        defer { rig.filter.stop() }
        rig.lease()
        var connector = UpstreamConnector.guarded
        connector.proxied = program.network
        let guest = DivertedStreamsTests.Stream(port: 40_200)
        let entry = DivertEntry(
            remote: TestFrames.address("198.18.0.5"), remotePort: 80, kind: .http, rule: nil, name: nil,
            remoteIsMac: false)
        let relay = HTTPRelay(
            connection: HandedConnection(guest) {}, entry: entry, guest: TestFrames.guest4, guestPort: 40_200,
            filter: rig.filter, connector: connector, ended: { _ in })
        relay.start(on: DispatchQueue(label: "com.osmates.tests.relay"))
        let request = Array("GET / HTTP/1.1\r\nHost: example.com\r\n\r\n".utf8)
        guest.send(request)
        if isRefused {
            try await eventually { guest.closed == true }
        } else {
            try await eventually { Array(program.server.written) == request }
            program.server.send(Array("HTTP/1.1 204 No Content\r\n\r\n".utf8))
            try await eventually { String(decoding: guest.written, as: UTF8.self).hasPrefix("HTTP/1.1 204") }
            relay.cancel()
        }
        #expect(
            program.connections == [
                .init(address: IPAddress("192.168.65.1")!, port: 53),
                .init(address: IPAddress("198.18.0.5")!, port: 80),
            ])
        #expect(rig.resolver.queries.isEmpty)
    }

    @Test func tellsWhatIsWrongWithTheProxy() async {
        let rig = FilterRig(policy: .open)
        var problems = rig.filter.proxyProblems.makeAsyncIterator()
        rig.filter.noteProxy(.unreachable)
        #expect(await problems.next() == .some(.unreachable))
        rig.filter.noteProxy(nil)
        #expect(await problems.next() == .some(nil))
        rig.filter.stop()
        #expect(await problems.next() == nil)
    }
}
