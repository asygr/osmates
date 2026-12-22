import CryptoKit
import Foundation
import OSMatesFakeMac
import OSMatesMobileApplication
import OSMatesMobileDevice
import OSMatesMobileDomain
import OSMatesMobileTesting
import OSMatesRemoteAPI
import OSMatesRemoteProtocol
import Testing

@testable import OSMatesMobileClient

let agent = UserAgent(appVersion: "0.9.0", model: "iPhone18,1", system: "iOS 27.1")
let phone = DeviceDescription(name: "iPhone", kind: .iPhone, model: "iPhone18,1")

// The real client on a real TLS connection.
@Suite(.timeLimit(.minutes(1))) struct ConnectionTests {
    // Removing this device needs no confirmation today. A later Mac may ask for one.
    static let strictRules = OperationRule.all.merging([
        Operations.RemoveDevice.id: OperationRule(risk: .confirm, callers: [.device], isRepeatSafe: true)
    ]) { $1 }

    let server: TLSMac
    let keys: MemoryKeys
    let secret = Data(repeating: 7, count: 32)

    init() async throws {
        server = try await TLSMac()
        keys = try MemoryKeys()
    }

    var pairing: PairingClient { PairingClient(keys: keys, agent: agent) }
    var connector: MacConnector { MacConnector(keys: keys, agent: agent) }

    func scannedCode(at server: TLSMac? = nil) throws -> ScannedCode {
        let server = server ?? self.server
        server.desk.open(.scan(secret: secret))
        let link = PairingLink(
            name: "Mac Studio", tlsKeyHash: server.pin.sha256, secret: secret, addresses: [server.address.text])
        return try pairing.code(in: try #require(link.url).absoluteString)
    }

    func pairByCode(at server: TLSMac? = nil) async throws -> PairedMac {
        let server = server ?? self.server
        let conversation = try await pairing.ask(.code(try scannedCode(at: server)), as: phone, isFirst: true)
        defer { conversation.close() }
        server.desk.answer(allows: true)
        return try await conversation.allowed()
    }

    @Test func aCodePairsAndBothSidesShowTheSameDigits() async throws {
        let conversation = try await pairing.ask(.code(try scannedCode()), as: phone, isFirst: true)
        defer { conversation.close() }

        #expect(conversation.digits.count == 6)
        #expect(server.desk.question?.digits == conversation.digits)
        #expect(server.desk.question?.deviceName == "iPhone")
        server.desk.answer(allows: true)
        let mac = try await conversation.allowed()
        #expect(mac.id == server.mac.id && mac.pin == server.pin && mac.addresses == [server.address])
    }

    @Test func anAddressPairsAndBothSidesShowTheSameDigits() async throws {
        server.desk.open(.compare)
        let conversation = try await pairing.ask(.address(server.address), as: phone, isFirst: true)
        defer { conversation.close() }

        #expect(server.desk.question?.digits == conversation.digits)
        server.desk.answer(allows: true)
        #expect(try await conversation.allowed().pin == server.pin)
    }

    @Test func anAnswerThatComesLaterIsWaitedFor() async throws {
        let conversation = try await pairing.ask(.code(try scannedCode()), as: phone, isFirst: true)
        defer { conversation.close() }
        let mac = Task { try await conversation.allowed() }
        try await Task.sleep(for: .milliseconds(200))
        server.desk.answer(allows: true)

        #expect(try await mac.value.id == server.mac.id)
    }

    @Test func aWaitWithoutAnAnswerIsFollowedByAnother() async throws {
        let pairing = PairingClient(keys: keys, agent: agent, wait: 1)
        let conversation = try await pairing.ask(.code(try scannedCode()), as: phone, isFirst: true)
        defer { conversation.close() }
        let mac = Task { try await conversation.allowed() }
        func waits() -> Int { server.mac.transport.requests.count { $0.path?.hasSuffix("wait=1") == true } }
        #expect(try await eventually { waits() >= 2 })
        server.desk.answer(allows: true)

        #expect(try await mac.value.id == server.mac.id)
    }

    @Test func theMacEndsAWaitBeforeURLSessionDoes() {
        #expect(PinnedSession.idleTimeout - TimeInterval(RemotePairing.wait) >= 10)
    }

    @Test func anotherKeyInThePairingByAddressEndsIt() async throws {
        server.desk.open(.compare)
        let conversation = try await pairing.ask(.address(server.address), as: phone, isFirst: true)
        defer { conversation.close() }
        try await server.change(to: P256.Signing.PrivateKey())
        server.desk.answer(allows: true)

        await #expect(throws: PairingFailure.mac(.otherComputer)) { _ = try await conversation.allowed() }
    }

    @Test func theMacsNoIsOne() async throws {
        let conversation = try await pairing.ask(.code(try scannedCode()), as: phone, isFirst: true)
        defer { conversation.close() }
        server.desk.answer(allows: false)

        await #expect(throws: PairingFailure.refused) { try await conversation.allowed() }
    }

    @Test func cancellingTakesTheQuestionAway() async throws {
        let conversation = try await pairing.ask(.code(try scannedCode()), as: phone, isFirst: true)
        await conversation.cancel()
        conversation.close()

        #expect(server.desk.question == nil)
    }

    @Test func anOldCodeSaysSo() async throws {
        let code = try scannedCode()
        server.desk.open(.scan(secret: Data(repeating: 8, count: 32)))

        await #expect(throws: PairingFailure.codeOutOfDate) {
            _ = try await pairing.ask(.code(code), as: phone, isFirst: true)
        }
    }

    @Test func aCodeForAnotherComputerDoesNotPair() async throws {
        var code = try scannedCode()
        code.pin = KeyPin(sha256: Data(repeating: 9, count: 32))

        await #expect(throws: PairingFailure.mac(.otherComputer)) {
            _ = try await pairing.ask(.code(code), as: phone, isFirst: true)
        }
        #expect(server.desk.question == nil)
    }

    @Test func onlyAMacsCodeIsOne() {
        #expect(throws: PairingFailure.notAPairingCode) { try pairing.code(in: "https://osmates.com") }
        #expect(throws: PairingFailure.notAPairingCode) { try pairing.code(in: "") }
        #expect(throws: PairingFailure.mac(.appTooOld)) { try pairing.code(in: "osmates://pair?v=2") }
    }

    @Test func aPairedDeviceReadsTheMac() async throws {
        let connection = try await connector.connect(to: try await pairByCode())
        defer { connection.link.close() }

        #expect(connection.address == server.address)
        #expect(connection.details.name == "Mac Studio" && connection.details.appVersion == "0.9.0")
        let machines = try await connection.link.machines()
        #expect(machines.map(\.name) == ["Debian", "Windows 11", "Ubuntu CI"])
        #expect(try await connection.link.machine("m1").displays == [.init(width: 1920, height: 1200)])
        let picture = try #require(try await connection.link.picture(of: "m1", unlessTagged: nil))
        #expect(picture.png.count == 4)
        #expect(try await connection.link.picture(of: "m1", unlessTagged: picture.tag) == nil)
    }

    @Test func everyRequestNamesTheApp() async throws {
        let connection = try await connector.connect(to: try await pairByCode())
        connection.link.close()

        let agents = Set(server.mac.transport.requests.map { $0.headerFields[.userAgent] })
        #expect(agents == ["OSMates/0.9.0 (iPhone18,1; iOS 27.1)"])
    }

    @Test func eventsArriveAndGoOnAfterTheLastOne() async throws {
        let mac = try await pairByCode()
        let first = try await connector.connect(to: mac)
        var events = first.link.events(after: nil).makeAsyncIterator()
        #expect(try await events.next()?.change == .caughtUp)
        server.mac.api.change("m2") { $0.summary.state = .init(.off) }
        let change = try #require(try await events.next())
        #expect(change.change == .machine("m2"))
        first.link.close()

        server.mac.api.change("m3") { $0.summary.name = "CI" }
        let second = try await connector.connect(to: mac)
        defer { second.link.close() }
        var later = second.link.events(after: change.id).makeAsyncIterator()
        #expect(try await later.next()?.change == .machine("m3"))
        #expect(try await later.next()?.change == .caughtUp)
    }

    @Test func aRemovedDeviceIsTold() async throws {
        let mac = try await pairByCode()
        server.desk.remove(try await keys.tls().publicKey.thumbprint)

        await #expect(throws: MacFailure.removed) { _ = try await connector.connect(to: mac) }
    }

    @Test func removingThisDeviceIsSaidToTheMac() async throws {
        let mac = try await pairByCode()
        let connection = try await connector.connect(to: mac)
        try await connection.link.removeThisDevice()
        connection.link.close()

        #expect(!server.desk.isPaired(try await keys.tls().publicKey.thumbprint))
    }

    @Test func aMacThatAsksForAConfirmationGetsOne() async throws {
        let strict = try await TLSMac(rules: Self.strictRules)
        let connection = try await connector.connect(to: try await pairByCode(at: strict))
        defer { connection.link.close() }
        try await connection.link.removeThisDevice()

        #expect(!strict.desk.isPaired(try await keys.tls().publicKey.thumbprint))
        let sent = strict.mac.transport.requests.filter { $0.method == .delete }
        #expect(sent.map { $0.headerFields[.signature] == nil } == [true, false])
        #expect(sent.allSatisfy { $0.headerFields[.userAgent] == agent.text })
    }

    @Test func aDeviceWithoutAPasscodeIsToldThatItCannotConfirm() async throws {
        let strict = try await TLSMac(rules: Self.strictRules)
        let keys = try MemoryKeys(hasPasscode: false)
        let conversation = try await PairingClient(keys: keys, agent: agent)
            .ask(.code(try scannedCode(at: strict)), as: phone, isFirst: true)
        strict.desk.answer(allows: true)
        let mac = try await conversation.allowed()
        conversation.close()
        let connection = try await MacConnector(keys: keys, agent: agent).connect(to: mac)
        defer { connection.link.close() }

        await #expect { try await connection.link.removeThisDevice() } throws: { error in
            if case .refused(let problem) = error as? MacFailure {
                problem.code == "confirmationInvalid"
            } else {
                false
            }
        }
    }

    @Test func aStrangersConnectionEndsAfterTheMacsKey() async throws {
        let mac = try await pairByCode()
        let stranger = MacConnector(keys: try MemoryKeys(), agent: agent)

        await #expect(throws: MacFailure.endedAfterKey) { _ = try await stranger.connect(to: mac) }
    }

    @Test func anotherKeyAtTheAddressIsAnotherComputer() async throws {
        var mac = try await pairByCode()
        mac.pin = KeyPin(sha256: Data(repeating: 9, count: 32))

        await #expect(throws: MacFailure.otherComputer) { _ = try await connector.connect(to: mac) }
    }

    @Test func anAddressThatAnswersWinsOverOnesThatDoNot() async throws {
        var mac = try await pairByCode()
        // Port 1 refuses at once.
        mac.addresses = [MacAddress(host: "127.0.0.1", port: 1), server.address]
        let connection = try await connector.connect(to: mac)
        connection.link.close()

        #expect(connection.address == server.address)
    }

    @Test func aMacThatIsOffIsUnreachable() async throws {
        let mac = try await pairByCode()
        server.stop()

        await #expect(throws: MacFailure.unreachable) { _ = try await connector.connect(to: mac) }
    }

    @Test func aClosedLinkRefusesWithoutACrash() async throws {
        let connection = try await connector.connect(to: try await pairByCode())
        connection.link.close()

        await #expect(throws: MacFailure.unreachable) { _ = try await connection.link.machines() }
    }

    @Test func aNewNameOfTheMacArrives() async throws {
        let mac = try await pairByCode()
        let library = MacLibrary(store: MemoryStore([mac]), connector: connector, paths: FakePaths())
        await library.start()
        var updates = library.updates.makeAsyncIterator()
        while let contents = await updates.next(), contents.first?.isCurrent != true {}
        server.mac.api.changeMac { $0.name = "Studio" }
        while let contents = await updates.next(), contents.first?.mac.name != "Studio" {}
        await library.stop()
    }

    @Test func aDeletedMachineLeavesTheLibrary() async throws {
        let mac = try await pairByCode()
        let library = MacLibrary(store: MemoryStore([mac]), connector: connector, paths: FakePaths())
        await library.start()
        var updates = library.updates.makeAsyncIterator()
        while let contents = await updates.next(), contents.first?.machines?.count != 3 {}
        server.mac.api.removeMachine("m1")
        while let contents = await updates.next(), contents.first?.machines?.count != 2 {}
        await library.stop()
    }

    // The keeper and the client together, over a cut and back.
    @Test func theLibraryFollowsARealMacOverACut() async throws {
        let mac = try await pairByCode()
        let library = MacLibrary(store: MemoryStore([mac]), connector: connector, paths: FakePaths())
        await library.start()
        var updates = library.updates.makeAsyncIterator()
        while let contents = await updates.next(), contents.first?.machines?.count != 3 {}
        server.cut()
        server.mac.api.change("m1") { $0.summary.name = "Debian 13" }
        while let contents = await updates.next(), contents.first?.machines?.first?.name != "Debian 13" {}
        await library.stop()
    }
}

extension MacLibrary.Contents {
    var first: MacSnapshot? { if case .macs(let macs) = self { macs.first } else { nil } }
}
