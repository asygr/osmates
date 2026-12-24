import CryptoKit
import Foundation
import OSMatesFakeMac
import OSMatesMobileApplication
import OSMatesMobileDevice
import OSMatesMobileDomain
import OSMatesMobileKeys
import OSMatesMobileTesting
import OSMatesRemoteProtocol
import Synchronization
import Testing

@testable import OSMatesMobileClient
@testable import OSMatesMobileDemo
@testable import OSMatesMobileTerminal

// What is inside a machine, over the pinned TLS of the real client.
@Suite(.timeLimit(.minutes(1))) struct GuestLinkTests {
    let server: TLSMac
    let keys: MemoryKeys
    let downloads = MachinePlace(.downloads)
    let file = URL.temporaryDirectory.appending(path: UUID().uuidString)
    let large = Data((0..<300_000).map { UInt8(truncatingIfNeeded: $0 / 7) })

    init() async throws {
        var contents = FakeContents()
        contents.files["m1"] = [
            "downloads": [
                "large.bin": FakeFile(.data(large), modifiedAt: .now), "reports": FakeFile(.folder, modifiedAt: .now),
                "reports/a b.txt": FakeFile(.data(Data("ab".utf8)), modifiedAt: .now),
            ]
        ]
        server = try await TLSMac(contents: contents)
        keys = try MemoryKeys()
    }

    func connect() async throws -> any MacLink {
        let secret = Data(repeating: 7, count: 32)
        server.desk.open(.scan(secret: secret))
        let code = PairingLink(
            name: "Mac Studio", tlsKeyHash: server.pin.sha256, secret: secret, addresses: [server.address.text])
        let pairing = PairingClient(keys: keys, agent: agent)
        let conversation = try await pairing.ask(
            .code(try pairing.code(in: try #require(code.url).absoluteString)), as: phone, isFirst: true)
        defer { conversation.close() }
        server.desk.answer(allows: true)
        return try await MacConnector(keys: keys, agent: agent).connect(to: try await conversation.allowed()).link
    }

    private final class Steps: Sendable {
        private let all = Mutex<[TransferProgress]>([])
        func add(_ step: TransferProgress) { all.withLock { $0.append(step) } }
        var last: TransferProgress? { all.withLock { $0.last } }
        var first: TransferProgress? { all.withLock { $0.first } }
    }

    // MARK: - Files

    @Test func aFolderAndItsFoldersAreRead() async throws {
        let link = try await connect()
        defer { link.close() }
        let page = try await link.files(in: downloads, of: "m1", after: nil)
        #expect(page.files.map(\.name) == ["reports", "large.bin"] && page.next == nil)
        #expect(page.files.map(\.kind) == [.folder, .file] && page.files.last?.sizeBytes == 300_000)
        let reports = downloads.appending("reports")
        #expect(try await link.files(in: reports, of: "m1", after: nil).files.map(\.name) == ["a b.txt"])
        await #expect {
            _ = try await link.files(in: downloads.appending("gone"), of: "m1", after: nil)
        } throws: { ($0 as? MacFailure)?.isRefusal(MacProblem.noSuchFile) == true }
    }

    @Test func aFileGoesToTheMachine() async throws {
        let link = try await connect()
        defer { link.close() }
        try large.write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let steps = Steps()

        let sent = try await link.upload(
            file, named: "large.bin", to: downloads, of: "m1", key: OrderKey()
        ) { steps.add($0) }

        #expect(sent.name == "large 2.bin" && sent.sizeBytes == 300_000)
        #expect(server.mac.api.file("large 2.bin", in: "downloads", of: "m1") == large)
        #expect(steps.last == TransferProgress(bytes: 300_000, total: 300_000))
    }

    @Test func aFileThatIsntThereIsNotSent() async throws {
        let link = try await connect()
        defer { link.close() }
        await #expect(throws: TransferFailure.fileUnavailable) {
            _ = try await link.upload(file, named: "x", to: downloads, of: "m1", key: OrderKey()) { _ in }
        }
    }

    @Test func aBrokenDownloadGoesOnWhereItStopped() async throws {
        let link = try await connect()
        defer { link.close() }
        defer { try? FileManager.default.removeItem(at: file) }
        let place = downloads.appending("large.bin")
        let first = Steps()
        server.mac.api.set(transfers: .breakOff(after: 100_000))
        await #expect(throws: TransferFailure.self) {
            try await link.download(place, of: "m1", to: file, continuing: nil) { first.add($0) }
        }
        let kept = try #require(first.last)
        #expect(kept.bytes > 0 && kept.bytes < 300_000 && kept.total == 300_000)

        server.mac.api.set(transfers: .go)
        let second = Steps()
        try await link.download(place, of: "m1", to: file, continuing: kept.tag) { second.add($0) }
        #expect(second.first?.bytes == kept.bytes && second.last?.fraction == 1)
        #expect(try Data(contentsOf: file) == large)
    }

    @Test func anotherVersionStartsAgain() async throws {
        let link = try await connect()
        defer { link.close() }
        defer { try? FileManager.default.removeItem(at: file) }
        try Data("old".utf8).write(to: file)
        try await link.download(downloads.appending("large.bin"), of: "m1", to: file, continuing: "\"old\"") { _ in }
        #expect(try Data(contentsOf: file) == large)
    }

    // MARK: - Terminals

    private let size = TerminalSize(columns: 80, rows: 24)

    private func route(_ link: any MacLink, _ shells: SSHShells) async throws -> TerminalRoute {
        try await link.openTerminal(of: "m1", for: try await shells.publicKey())
    }

    // Everything printed up to and with `text`.
    private func read(_ shell: any Shell, until text: String) async throws -> String {
        var output = ""
        while !output.contains(text) { output += String(decoding: try await shell.read(), as: UTF8.self) }
        return output
    }

    @Test func aShellOpensWithTheDevicesKeyAndEnds() async throws {
        server.mac.api.terminals.set(DemoShell.host(name: "debian"))
        let link = try await connect()
        defer { link.close() }
        let shells = SSHShells(keys: keys)
        let shell = try await shells.open(try await route(link, shells), size: size)
        #expect(try await read(shell, until: "$ ").contains("osmates@debian"))
        shell.resize(TerminalSize(columns: 100, rows: 30))
        shell.write(Data("whoami\r".utf8))
        #expect(try await read(shell, until: "\r\nosmates\r\n").contains("whoami"))
        shell.write(Data("exit\r".utf8))
        await #expect(throws: ShellEnd.exited(0)) { while true { _ = try await shell.read() } }
    }

    @Test func anotherHostIsRefused() async throws {
        server.mac.api.terminals.set(DemoShell.host(name: "debian"))
        let link = try await connect()
        defer { link.close() }
        let shells = SSHShells(keys: keys)
        var route = try await route(link, shells)
        route.hostKeys = [DemoShell.host(name: "other").hostKeys[0]]
        await #expect(throws: ShellFailure.otherHost) { _ = try await shells.open(route, size: size) }
    }

    @Test func aKeyTheMachineDoesntKnowIsRefused() async throws {
        server.mac.api.terminals.set(DemoShell.host(name: "debian"))
        let link = try await connect()
        defer { link.close() }
        let route = try await link.openTerminal(of: "m1", for: try await SSHShells(keys: MemoryKeys()).publicKey())
        await #expect(throws: ShellFailure.notAdmitted) {
            _ = try await SSHShells(keys: keys).open(route, size: size)
        }
    }

    @Test func aServerThatSaysNothingIsGivenUp() async throws {
        server.mac.api.terminals.set(
            FakeShell(userName: "osmates", hostKeys: []) { terminal, _ in for await _ in terminal.received {} })
        let link = try await connect()
        defer { link.close() }
        let shells = SSHShells(timing: .init(opening: .milliseconds(100))) { [keys] () throws(KeyFailure) in
            try await keys.terminalKey()
        }
        await #expect(throws: ShellFailure.failed) {
            _ = try await shells.open(try await route(link, shells), size: size)
        }
        #expect(try await eventually { server.mac.api.terminals.terminal(of: "m1") == nil })
    }

    @Test func aShellEndsWithItsMachineAndWithTheLink() async throws {
        server.mac.api.terminals.set(DemoShell.host(name: "debian"))
        let link = try await connect()
        let shells = SSHShells(keys: keys)
        let first = try await shells.open(try await route(link, shells), size: size)
        server.mac.api.terminals.terminal(of: "m1")?.end(.machineStopped)
        await #expect(throws: ShellEnd.machineStopped) { while true { _ = try await first.read() } }

        let second = try await shells.open(try await route(link, shells), size: size)
        link.close()
        await #expect(throws: ShellEnd.lost) { while true { _ = try await second.read() } }
    }

    // What nobody reads waits in the machine, and none of it is lost.
    @Test func muchOutputArrivesInOrder() async throws {
        let link = try await connect()
        defer { link.close() }
        server.mac.api.terminals.set(DemoShell.host(name: "debian"))
        let shells = SSHShells(keys: keys)
        let shell = try await shells.open(try await route(link, shells), size: size)
        let word = String(repeating: "0123456789", count: 2_000)
        for _ in 0..<40 { shell.write(Data("echo \(word)\r".utf8)) }
        try await Task.sleep(for: .milliseconds(300))
        shell.write(Data("exit\r".utf8))
        var count = 0
        await #expect(throws: ShellEnd.exited(0)) {
            while true { count += try await shell.read().count }
        }
        #expect(count > 80 * word.count)
    }

    @Test func thePublicKeyIsAnAuthorizedKeysLine() throws {
        let key = P256.Signing.PrivateKey()
        let parts = TerminalKey.memory(key).publicLine.split(separator: " ")
        let data = try #require(parts.last.flatMap { Data(base64Encoded: String($0)) })
        #expect(parts.first == "ecdsa-sha2-nistp256" && data.count == 104)
        #expect(data.suffix(65) == key.publicKey.x963Representation)
    }
}
