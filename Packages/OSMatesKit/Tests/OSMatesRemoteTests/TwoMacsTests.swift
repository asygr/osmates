import Foundation
import OSMatesDomain
import OSMatesExpectations
import OSMatesMCP
import OSMatesMobileApplication
import OSMatesMobileClient
import OSMatesMobileDomain
import OSMatesMobileQuestions
import OSMatesPlatform
import OSMatesRemoteAPI
import OSMatesRemoteProtocol
import OSMatesTesting
import Testing

@testable import OSMatesApplication
@testable import OSMatesMacClient
@testable import OSMatesRemote

// One Mac as a client of another over TLS, both in this process (ADR-0279).
@Suite(.timeLimit(.minutes(1))) struct TwoMacsTests {
    typealias Mac = MobileAppPairingTests.Mac

    struct NoPaths: NetworkPaths {
        func changes() -> AsyncStream<NetworkPath> { AsyncStream { _ in } }
    }

    // Both persons say yes.
    static func pair(_ client: ClientMac, with mac: Mac) async throws -> KnownMac {
        _ = try await mac.open(.compare)
        let asked = try await client.pairing.ask(mac.address.text)
        let question = try #require(try await mac.question())
        #expect(question.digits == asked.digits && question.kind == .mac && question.name == "MacBook")
        let answer = Task { try await asked.allowed() }
        _ = try await mac.world.access.answerDevicePairing(question.id, allow: true)
        let paired = try #require(KnownMac(try await answer.value))
        try await client.addKnownMac(paired)
        return paired
    }

    @Test func pairsReadsAndIsRemoved() async throws {
        let (mac, client) = (try await Mac(), try await ClientMac())
        let paired = try await Self.pair(client, with: mac)
        #expect(paired.name == "Studio" && paired.id.rawValue == mac.world.keys.keys.macID)
        let device = try #require(
            try await mac.world.access.pairedDevicesStatus(after: nil, waiting: .zero).devices.first)
        #expect(device.id == paired.deviceID && device.kind == .mac)
        #expect(device.keys.answer == JWK(client.keys.answer.publicKey))

        let connection = try await client.connector.connect(to: OSMatesMobileDomain.PairedMac(paired))
        #expect(connection.details.name == "Studio")
        #expect(try await connection.link.machines().isEmpty)

        _ = try await mac.world.access.removePairedDevice(device.id)
        await #expect(throws: MacFailure.self) {
            _ = try await client.connector.connect(to: OSMatesMobileDomain.PairedMac(paired))
        }
        connection.link.close()
        await client.close()
        await mac.close()
    }

    @Test func theOtherMacsNoEndsThePairing() async throws {
        let (mac, client) = (try await Mac(), try await ClientMac())
        _ = try await mac.open(.compare)
        let asked = try await client.pairing.ask(mac.address.text)
        let question = try #require(try await mac.question())
        let answer = Task { try await asked.allowed() }
        _ = try await mac.world.access.answerDevicePairing(question.id, allow: false)
        await #expect(throws: PairingFailure.refused) { _ = try await answer.value }
        #expect(try await client.knownMacs(after: nil, waiting: .zero).macs.isEmpty)
        await client.close()
        await mac.close()
    }

    // Either closes the app's socket, which takes the question away on the other Mac.
    @Test(arguments: [false, true]) func leavingOrANewKeyTakesTheQuestionAway(_ isNewKey: Bool) async throws {
        let (mac, client) = (try await Mac(), try await ClientMac())
        _ = try await mac.open(.compare)
        let asked = try await client.pairing.ask(mac.address.text)
        #expect(try await mac.question() != nil)
        if isNewKey {
            _ = try await client.remote.renewDeviceKey()
            await #expect(throws: PairingFailure.self) { _ = try await asked.allowed() }
        } else {
            await asked.cancel()
        }
        try await eventually(timeout: .seconds(10)) { try await mac.question() == nil }
        await client.close()
        await mac.close()
    }

    @Test func aMacThatIsNotThereSaysSo() async throws {
        let client = try await ClientMac()
        await #expect(throws: PairingFailure.self) { _ = try await client.pairing.ask("127.0.0.1:9") }
        await client.close()
    }

    // The library shows its machines, hears of changes, and orders with a confirmation of this Mac's.
    @Test func theLibraryFollowsAndOrders() async throws {
        let contract = try await ContractMac()
        let id = try await contract.make("dev")
        let mac = try await Mac(world: contract.devices, calls: contract.calls)
        let client = try await ClientMac()
        let paired = try await Self.pair(client, with: mac)
        let library = MacLibrary(store: KeptMacs(client), connector: client.connector, paths: NoPaths())
        let text: @Sendable (String, String) -> String = { "\($0) \($1)" }
        let feed = LibraryFeed(
            library: library, signer: AnswerSigner(keys: client.keys),
            reasons: .init(allow: { $0 }, undo: text, signIn: text, power: text))
        let seen = Shared<[OtherMac]>([])
        let reading = Task { for await macs in feed.macs() { seen.withLock { $0 = macs } } }
        await library.start()
        try await eventually(timeout: .seconds(10)) {
            seen.withLock { $0.first }.map { $0.isReachable && $0.machines.map(\.id) == [id] } == true
        }
        #expect(seen.withLock { $0.first?.machines.first?.state } == .stopped)

        try await feed.power(.start, of: id, on: paired.id)
        try await eventually(timeout: .seconds(10)) {
            seen.withLock { $0.first?.machines.first?.state } == .running
        }
        #expect(try await feed.sessionUndo(of: id, on: paired.id) == nil)
        try await feed.power(.shutDown, of: id, on: paired.id)
        try await eventually(timeout: .seconds(10)) {
            seen.withLock { $0.first?.machines.first?.state } == .stopped
        }
        // A confirmed order with a body, which a Linux machine refuses.
        try await feed.power(.start, of: id, on: paired.id)
        let refused = await #expect(throws: ServiceFailure.self) {
            try await feed.signIn(id, on: paired.id, locked: false)
        }
        #expect(refused?.explanation.code == "guestUnavailable")

        _ = try await client.forgetKnownMac(paired.id.rawValue)
        await library.reload()
        try await eventually(timeout: .seconds(10)) { seen.withLock { $0.isEmpty } }
        // An open screen doesn't try again for ever.
        await #expect(throws: MacFailure.removed) {
            _ = try await library.read(paired.id.rawValue) { link throws(MacFailure) in try await link.machines() }
        }
        reading.cancel()
        await library.stop()
        await client.close()
        await mac.close()
    }

    // A move asks over the connection of the moment, so either Mac's restart costs a question and nothing else.
    @Test func arrivalsAreAskedAboutAcrossRestarts() async throws {
        let mac = try await Mac()
        var client = try await ClientMac()
        let paired = try await Self.pair(client, with: mac)
        let targets = try await client.macs.targets()
        #expect(targets.map(\.mac) == [paired.id.rawValue] && targets.first?.problem?.code == .arrivalsOff)
        // A Mac that restarted has forgotten its jobs.
        #expect(try await client.macs.arrival("no-such-job", on: paired.id.rawValue) == .forgotten)

        client = try await client.restarted()
        #expect(await client.macs.isAny())
        #expect(try await client.macs.arrival("no-such-job", on: paired.id.rawValue) == .forgotten)
        await mac.close()
        // Out of reach is temporary, so that the move waits.
        let failure = await #expect(throws: ServiceFailure.self) {
            try await client.macs.arrival("job", on: paired.id.rawValue)
        }
        #expect(failure?.explanation.kind == .temporary)
        #expect(try await client.macs.targets().first?.problem?.code == .moveUnavailable)
        await client.close()
    }

    @Test func aProgramReachesTheOtherMacsTools() async throws {
        let opener = FakeRemoteSessionOpener()
        let agents = MCPEndpoint(
            rules: .devices, opener: opener,
            makeServer: MCPEndpoint.sessionServer(version: "1.0", recognizer: FakeTextRecognizer(), macName: "Studio"))
        let mac = try await Mac(agents: agents)
        let client = try await ClientMac()
        _ = try await Self.pair(client, with: mac)

        let socket = try await client.connect(.agent(mac: "Studio"))
        let lines = AgentLines(LineSocket(socket, limit: AgentLines.longest))
        let (input, program) = AsyncStream.makeStream(of: Data.self)
        let answers = Shared<[String]>([])
        let running = Task {
            try await lines.run(input: input) { line in
                answers.withLock { $0.append(String(decoding: line, as: UTF8.self)) }
            }
        }
        program.yield(Data(RemoteAgentsTests.initialize.utf8))
        try await eventually(timeout: .seconds(10)) { answers.withLock { $0.count } == 1 }
        #expect(answers.withLock { $0[0].contains("serverInfo") })
        program.yield(Data(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#.utf8))
        program.yield(Data(#"{"jsonrpc":"2.0","id":2,"method":"tools/list"}"#.utf8))
        try await eventually(timeout: .seconds(10)) { answers.withLock { $0.count } == 2 }
        #expect(answers.withLock { $0[1].contains(#""tools""#) })
        program.finish()
        #expect(try await running.value)

        let hello = try #require(opener.opened.first?.hello)
        guard case .device(_, let asked) = hello.credential else {
            Issue.record("\(hello.credential)")
            return
        }
        #expect(asked.client.key == ClientMac.program.key && asked.profile == .readOnly)
        await client.close()
        await mac.close()
    }

    // An `/mcp` that says nothing until the caller leaves or the test ends.
    final class SilentAgents: DeviceMCPEndpoint {
        let waiting = Shared(0)
        let isOver = Shared(false)

        func respond(
            to head: HTTPHead, body: Data, peer: String, of client: AgentClient, on mac: RemoteDeviceID
        ) async -> HTTPReply {
            waiting.withLock { $0 += 1 }
            while !Task.isCancelled, !isOver.withLock({ $0 }) { try? await Task.sleep(for: .milliseconds(5)) }
            return .answer(HTTPAnswer(status: 503))
        }
        func keep(open: Set<RemoteSessionID>, detached: [RemoteDetachedSession], sequence: UInt64) async {}
        func sweep() async {}
        func drain() async -> [RemoteDetachedSession] { [] }
        func closeAll() async {}
    }

    // The other Mac may still have this one's old key paired, so nothing goes on over it.
    @Test(arguments: [false, true]) func aForgottenMacOrANewKeyEndsWhatRuns(_ isNewKey: Bool) async throws {
        let agents = SilentAgents()
        let (mac, client) = (try await Mac(agents: agents), try await ClientMac())
        let paired = try await Self.pair(client, with: mac)
        let connection = try await client.connector.connect(to: OSMatesMobileDomain.PairedMac(paired))
        #expect(try await connection.link.machines().isEmpty)
        let lines = AgentLines(
            LineSocket(try await client.connect(.agent(mac: "Studio")), limit: AgentLines.longest))
        let (input, program) = AsyncStream.makeStream(of: Data.self)
        let running = Task { try await lines.run(input: input) { _ in } }
        program.yield(Data(#"{"jsonrpc":"2.0","id":2,"method":"tools/list"}"#.utf8))
        program.yield(Data(RemoteAgentsTests.initialize.utf8))
        try await eventually(timeout: .seconds(10)) { agents.waiting.withLock { $0 } == 2 }

        let started = ContinuousClock.now
        if isNewKey {
            #expect(try await client.remote.renewDeviceKey().dropped.map(\.name) == ["Studio"])
        } else {
            _ = try await client.forgetKnownMac("Studio")
        }
        #expect(try await !running.value, "the program didn't end it")
        await #expect(throws: (any Error).self) { _ = try await connection.link.machines() }
        #expect(ContinuousClock.now - started < .seconds(10))
        agents.isOver.withLock { $0 = true }
        await client.close()
        await mac.close()
    }
}
