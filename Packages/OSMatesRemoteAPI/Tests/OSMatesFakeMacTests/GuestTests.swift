import CryptoKit
import Foundation
import OSMatesFakeMac
import OSMatesRemoteAPI
import OSMatesRemoteProtocol
import OSMatesScreenViewer
import OSMatesScreenWire
import OpenAPIRuntime
import Testing

// What the fake Mac does inside a machine: files and terminals.
@Suite struct GuestTests {
    private typealias Schemas = Components.Schemas

    private let confirming = P256.Signing.PrivateKey()
    private var phone: Caller { Caller(id: "phone", kind: .device, confirmationKey: confirming.publicKey) }
    private let home = Schemas.FolderKind(value1: .home)

    private func key() -> String { "\"\(UUID().uuidString)\"" }

    private func problem(_ call: () async throws -> some Sendable) async -> Schemas.Problem? {
        do {
            _ = try await RemoteFailure.catching { try await call() }
            return nil
        } catch {
            return error.problem
        }
    }

    private func mac() throws -> FakeMac {
        var contents = FakeContents()
        let day = Date(timeIntervalSince1970: 0)
        contents.files["m1"] = [
            "home": [
                "b.txt": FakeFile(.data(Data("b".utf8)), modifiedAt: day), "a": FakeFile(.folder, modifiedAt: day),
                "a/c.txt": FakeFile(.data(Data("abc".utf8)), modifiedAt: day),
                "link": FakeFile(.link, modifiedAt: day),
            ]
        ]
        return try FakeMac(caller: phone, contents: contents)
    }

    @Test func aFolderIsListedInPages() async throws {
        let client = try mac().client([ProblemMiddleware()])
        func list(_ path: String?, _ limit: Int? = nil, _ cursor: String? = nil) async throws -> Schemas.FilePage {
            try await client.listFiles(
                path: .init(machineId: "m1"),
                query: .init(folder: home, path: path, limit: limit, cursor: cursor)
            ).ok.body.json
        }

        #expect(try await list(nil).items.map(\.name) == ["a", "b.txt", "link"])
        #expect(try await list(nil).items.map(\.kind.known) == [.folder, .file, .link])
        #expect(try await list("a").items.map(\.name) == ["c.txt"])
        let first = try await list(nil, 2)
        #expect(try await list(nil, 2, first.nextCursor).items.map(\.name) == ["link"])
        #expect(await problem { try await list("nowhere") }?.code.known == .noSuchFile)
        #expect(await problem { try await list("a/../..") }?.code.known == .outsideHome)
    }

    @Test func aNameThatIsTakenGetsANumber() async throws {
        let mac = try mac()
        func send(to path: String = "a") async throws -> String {
            try await mac.client([ProblemMiddleware()]).uploadFile(
                path: .init(machineId: "m1"), query: .init(folder: home, path: path, name: "c.txt"),
                headers: .init(idempotencyKey: key()), body: .binary(HTTPBody("new"))
            ).created.body.json.name
        }

        #expect(try await send() == "c 2.txt")
        #expect(try await send() == "c 3.txt")
        #expect(mac.api.file("a/c 3.txt", in: "home", of: "m1") == Data("new".utf8))
        #expect(await problem { try await send(to: "nowhere") }?.code.known == .noSuchFile)
    }

    @Test func aMachineWithoutItsAgentHasNoFiles() async throws {
        let mac = try mac()
        mac.api.set(guestProblem: ProblemError(409, .guestUnavailable, "It has no guest agent."), of: "m1")

        let refused = await problem {
            try await mac.client([ProblemMiddleware()]).listFiles(
                path: .init(machineId: "m1"), query: .init(folder: home)
            ).ok
        }

        #expect(refused?.code.known == .guestUnavailable)
    }

    @Test func aTicketOpensOneTerminal() async throws {
        let mac = try mac()
        mac.api.terminals.set(
            FakeShell(userName: "osmates", hostKeys: ["ssh-ed25519 AAAA"]) { terminal, key in
                terminal.send(Data(key.utf8))
                for await data in terminal.received { terminal.send(data) }
            })
        let opened = try await mac.client([ProblemMiddleware()]).openTerminal(
            path: .init(machineId: "m1"), body: .json(.init(publicKey: "ecdsa-sha2-nistp256 KEY"))
        ).created.body.json

        #expect(opened.socket._protocol == TerminalWire.subprotocol && opened.userName == "osmates")
        #expect(mac.api.screens.open(opened.socket.path, by: "phone") == nil)
        #expect(mac.api.terminals.open(opened.socket.path, by: "tablet") == nil)
        let again = try await mac.client([ProblemMiddleware()]).openTerminal(
            path: .init(machineId: "m1"), body: .json(.init(publicKey: "ecdsa-sha2-nistp256 KEY"))
        ).created.body.json
        let channel = try #require(mac.api.terminals.open(again.socket.path, by: "phone")).channel
        #expect(try await channel.receive() == Data("ecdsa-sha2-nistp256 KEY".utf8))
        channel.send(Data("hi".utf8))
        #expect(try await channel.receive() == Data("hi".utf8))
        #expect(mac.api.terminals.open(again.socket.path, by: "phone") == nil)
        mac.api.change("m1") { $0.summary.state = .init(.off) }
        await #expect(throws: ChannelEnd(.machineStopped)) { try await channel.receive() }
    }

    @Test func newHostKeysWaitForThePerson() async throws {
        let mac = try mac()
        mac.api.terminals.set(FakeShell(userName: "osmates", hostKeys: []) { _, _ in })
        mac.api.terminals.changeHostKeys(of: "m1", to: ["SHA256:new"])
        let client = mac.client([
            ProblemMiddleware(),
            ConfirmationMiddleware(macID: mac.id, keyID: confirming.publicKey.thumbprint) { [confirming] in
                try confirming.signature(for: $0).rawRepresentation
            },
        ])
        func open() async -> Schemas.Problem? {
            await problem {
                try await client.openTerminal(
                    path: .init(machineId: "m1"), body: .json(.init(publicKey: "ecdsa-sha2-nistp256 KEY"))
                ).created
            }
        }
        func accept(_ fingerprint: String) async -> Schemas.Problem? {
            await problem {
                try await client.acceptHostKeys(
                    path: .init(machineId: "m1"), headers: .init(idempotencyKey: key()),
                    body: .json(.init(fingerprints: [fingerprint]))
                ).noContent
            }
        }

        let changed = await open()
        #expect(changed?.code.known == .hostKeyChanged && changed?.fingerprints == ["SHA256:new"])
        #expect(await accept("SHA256:other")?.code.known == .changedSinceShown)
        #expect(await accept("SHA256:new") == nil)
        #expect(await open() == nil)
    }
}
