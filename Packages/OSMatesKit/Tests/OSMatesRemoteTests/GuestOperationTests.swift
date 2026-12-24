import Crypto
import Foundation
import OSMatesDomain
import OSMatesExpectations
import OSMatesRemoteAPI
import OSMatesRemoteProtocol
import OSMatesTesting
import OpenAPIRuntime
import Testing

@testable import OSMatesApplication
@testable import OSMatesRemote

// Files, the clipboard and the SSH keys of a machine, from a phone's request to the guest agent (ADR-0276).
@Suite(.timeLimit(.minutes(1))) struct GuestOperationTests {
    typealias Schemas = Components.Schemas

    private struct World {
        let mac: ContractMac
        let id: VirtualMachineID
        let guest: FakeGuestAgent

        init(running: Bool = true) async throws {
            mac = try await ContractMac()
            await mac.supervisor.notify(with: mac.calls.terminals)
            id = try await mac.make("Alpha")
            try await mac.start(id)
            let control = mac.launcher.controls.withLock { [id] in $0[id] }
            guest = try #require(control).guest
            if !running {
                try await mac.supervisor.pause(id)
                try await mac.supervisor.report(.paused, detail: nil, for: id)
            }
        }

        var path: String { id.description }

        func files(
            _ path: String? = nil, in folder: Schemas.FolderKind.Value1Payload = .downloads, limit: Int? = nil,
            cursor: String? = nil
        ) async throws -> Schemas.FilePage {
            try await mac.client.listFiles(
                path: .init(machineId: self.path),
                query: .init(folder: .init(value1: folder), path: path, limit: limit, cursor: cursor)
            ).ok.body.json
        }

        func upload(_ data: Data, as name: String, to path: String? = nil, saysSize: Bool = true) async throws
            -> Schemas.File
        {
            try await mac.client.uploadFile(
                path: .init(machineId: self.path),
                query: .init(folder: .init(value1: .downloads), path: path, name: name),
                headers: .init(idempotencyKey: MachineContractTests.key()),
                body: .binary(HTTPBody(data, length: saysSize ? .known(Int64(data.count)) : .unknown))
            ).created.body.json
        }

        func download(_ path: String, range: String? = nil, ifRange: String? = nil) async throws
            -> Operations.DownloadFile.Output
        {
            try await mac.client.downloadFile(
                path: .init(machineId: self.path),
                query: .init(folder: .init(value1: .downloads), path: path),
                headers: .init(range: range, ifRange: ifRange))
        }

        // A connection to its SSH port, as the helper asks for one.
        func terminal(_ key: String) async throws -> DeviceReply {
            let run = try await mac.devices.access.run("openTerminal", of: path, by: mac.phone.id)
            return try await mac.calls.openTerminal(in: path, key: key, run: run).0
        }

        func ends(of op: String) -> [[String: AuditValue]] {
            let tickets = mac.devices.audit.entries.compactMap { entry -> AuditTicket? in
                if case .call(let call, _, _, let ticket) = entry, call.op == op { ticket } else { nil }
            }
            return mac.devices.audit.entries.compactMap { entry in
                if case .result(let ticket?, _, let detail) = entry, tickets.contains(ticket) { detail } else { nil }
            }
        }
    }

    private func code(_ call: () async throws -> some Sendable) async -> Schemas.ProblemCode.Value1Payload? {
        do {
            _ = try await RemoteFailure.catching { try await call() }
            return nil
        } catch {
            return error.problem?.code.known
        }
    }

    private static func deviceKey(_ key: P256.Signing.PrivateKey = .init()) -> String {
        func field(_ data: Data) -> Data {
            withUnsafeBytes(of: UInt32(data.count).bigEndian) { Data($0) } + data
        }
        let type = "ecdsa-sha2-nistp256"
        let blob =
            field(Data(type.utf8)) + field(Data("nistp256".utf8)) + field(key.publicKey.x963Representation)
        return "\(type) \(blob.base64EncodedString())"
    }

    // MARK: - Files

    @Test func aFolderComesInPages() async throws {
        let world = try await World()
        world.guest.home.files = ["downloads/Work/a.txt": Data("a".utf8), "downloads/b.txt": Data("bb".utf8)]
        let first = try await world.files(limit: 1)
        #expect(first.items.map(\.name) == ["Work"] && first.items.first?.kind.known == .folder)
        let second = try await world.files(limit: 1, cursor: try #require(first.nextCursor))
        #expect(second.items.map(\.name) == ["b.txt"] && second.items.first?.sizeBytes == 2)
        #expect(second.nextCursor == nil)
        #expect(try await world.files("Work").items.map(\.name) == ["a.txt"])
        #expect(await code { try await world.files("Play") } == .noSuchFile)
        #expect(await code { try await world.files("Work/../..") } == .outsideHome)
        #expect(await code { try await world.files(cursor: "?") } == .invalidRequest)
    }

    @Test func aFileGoesThereAndComesBack() async throws {
        let world = try await World()
        let data = Data((0..<1_000_000).map { UInt8(truncatingIfNeeded: $0 / 251) })
        #expect(try await world.upload(data, as: "photo.heic").name == "photo.heic")
        #expect(try await world.upload(data, as: "photo.heic").name == "photo 2.heic")
        #expect(world.guest.home.files["downloads/photo.heic"] == data && world.guest.home.parts.isEmpty)

        let answer = try await world.download("photo.heic").ok
        #expect(try await Data(collecting: answer.body.binary, upTo: data.count) == data)
        #expect(answer.headers.xContentTypeOptions == "nosniff")
        #expect(answer.headers.contentDisposition == "attachment; filename*=UTF-8''photo.heic")
        let tag = try #require(answer.headers.eTag)

        let rest = try await world.download("photo.heic", range: "bytes=999990-", ifRange: tag).partialContent
        #expect(try await Data(collecting: rest.body.binary, upTo: 100) == data.suffix(10))
        #expect(rest.headers.contentRange == "bytes 999990-999999/1000000")
        let whole = try await world.download("photo.heic", range: "bytes=10-", ifRange: "\"other\"").ok
        #expect(try await Data(collecting: whole.body.binary, upTo: data.count).count == data.count)
        #expect(await code { try await world.download("photo.heic", range: "bytes=1000000-").ok } == .invalidRequest)
        #expect(await code { try await world.download("nothing").ok } == .noSuchFile)
    }

    @Test func theTrailHasANameAndASizeAndNoFolder() async throws {
        let world = try await World()
        world.guest.home.files["downloads/Taxes/"] = Data()
        _ = try await world.upload(Data("1234".utf8), as: "2026.pdf", to: "Taxes")
        let sent = try #require(world.ends(of: "uploadFile").last)
        #expect(sent["name"] == "2026.pdf" && sent["size"] == AuditValue(4) && sent["direction"] == "toMachine")
        let answer = try await world.download("Taxes/2026.pdf").ok
        _ = try await Data(collecting: answer.body.binary, upTo: 4)
        let got = try #require(world.ends(of: "downloadFile").last)
        #expect(got["name"] == "2026.pdf" && got["size"] == AuditValue(4) && got["direction"] == "toDevice")
        #expect(!"\(world.mac.devices.audit.entries)".contains("Taxes"))
    }

    @Test(arguments: [
        (HomeFileRefusal.denied, Schemas.ProblemCode.Value1Payload.guestRefused), (.noSpace, .insufficientSpace),
        (.notSignedIn, .guestNotSignedIn), (.outsideHome, .outsideHome), (.noSuchFile, .guestRefused),
    ])
    func aRefusedUploadSaysWhy(
        _ refusal: HomeFileRefusal, _ expected: Schemas.ProblemCode.Value1Payload
    ) async throws {
        let world = try await World()
        world.guest.home.refusal = refusal
        #expect(await code { try await world.upload(Data("a".utf8), as: "a") } == expected)
    }

    // The machine's disk is too full from the start, or fills up in the middle.
    @Test(arguments: [true, false]) func anUploadWithoutRoomLeavesNothing(_ saysSize: Bool) async throws {
        let world = try await World()
        world.guest.home.room = HomeFileRequest.maximumChunk
        #expect(
            await code {
                try await world.upload(Data(count: HomeFileRequest.maximumChunk + 1), as: "a", saysSize: saysSize)
            }
                == .insufficientSpace)
        #expect(world.guest.home.parts.isEmpty && world.guest.home.files["downloads/a"] == nil)
        #expect(world.guest.home.requests.count == (saysSize ? 1 : 4))
    }

    @Test(arguments: ["", "..", "a/b", "a\nb", String(repeating: "a", count: 256)])
    func aNameThatIsNoneIsRefused(_ name: String) async throws {
        let world = try await World()
        #expect(await code { try await world.upload(Data(), as: name) } == .invalidRequest)
        #expect(world.guest.home.requests.isEmpty)
    }

    @Test func filesAreTheirsWhoIsAtTheScreen() async throws {
        let world = try await World()
        world.guest.session = GuestSessionState(isGraphical: true, user: "guest")
        _ = try await world.files()
        #expect(world.guest.home.requests.last?.place.user == "guest")
        world.guest.session = GuestSessionState(isGraphical: true, user: nil)
        #expect(await code { try await world.files() } == .guestNotSignedIn)
        world.guest.session = GuestSessionState(isGraphical: false, user: nil)
        _ = try await world.files()
        #expect(world.guest.home.requests.last?.place.user == "me")
    }

    @Test func aPausedMachineHasNoneOfIt() async throws {
        let world = try await World(running: false)
        #expect(await code { try await world.files() } == .machinePaused)
        guard case .problem(let problem) = try await world.terminal(Self.deviceKey()) else {
            Issue.record("a terminal in a paused machine")
            return
        }
        #expect(problem.code == .machinePaused)
    }

    // MARK: - Transfers of osmatesd

    private func open(_ name: String, in world: World) async throws -> UUID {
        let run = try await world.mac.devices.access.run("uploadFile", of: world.path, by: world.mac.phone.id)
        let call = DeviceFileCall.openUpload(
            .init(machine: world.path, folder: .downloads, path: ""), name: name, size: nil, run: run)
        guard case .files(.upload(let id)) = try await world.mac.calls.answer(.files(call, by: world.mac.phone.id))
        else { throw ServiceError.invalidInput("no upload") }
        return id
    }

    @Test func aTransferIsItsDevicesAndGoesWithIt() async throws {
        let world = try await World()
        let id = try await open("a", in: world)
        #expect(world.guest.home.parts.count == 1)
        let stranger = DeviceWorld.device().id
        #expect(
            try await world.mac.calls.answer(.files(.write(id, offset: 0, data: Data([1])), by: stranger))
                == .refused(.notPaired))
        #expect(
            try await world.mac.calls.answer(
                .files(.write(id, offset: 7, data: Data([1])), by: world.mac.phone.id)) == .refused(.notAdmitted),
            "out of order")
        _ = try await world.mac.devices.access.removePairedDevice(world.mac.phone.id)
        try await eventually { world.guest.home.parts.isEmpty }
    }

    @Test func aDeviceHasSixteenAtOnce() async throws {
        let world = try await World()
        for number in 0..<DeviceFiles.mostPerDevice { _ = try await open("\(number)", in: world) }
        #expect(await code { try await world.upload(Data([1]), as: "one more") } == .machineBusy)
    }

    // MARK: - Clipboard

    @Test func theClipboardGoesBothWays() async throws {
        let world = try await World()
        func put(_ text: String) async throws {
            _ = try await world.mac.client.setClipboard(
                path: .init(machineId: world.path), body: .plainText(HTTPBody(text))
            ).noContent
        }
        func text() async throws -> String {
            let body = try await world.mac.client.getClipboard(path: .init(machineId: world.path)).ok.body.plainText
            return try await String(collecting: body, upTo: 1 << 20)
        }
        _ = try await world.mac.supervisor.change(.clipboard(.off), of: world.path)
        #expect(await code { try await text() } == .clipboardOff)
        _ = try await world.mac.supervisor.change(.clipboard(.both), of: world.path)
        #expect(await code { try await text() } == .clipboardEmpty)
        world.guest.copyInGuest(ClipboardContent(text: "from the guest"))
        #expect(try await text() == "from the guest")
        world.guest.copyInGuest(ClipboardContent(text: "a password"), concealed: true)
        #expect(await code { try await text() } == .clipboardEmpty)
        try await put("from the phone")
        #expect(world.guest.clipboard.last == "from the phone")
        #expect(!"\(world.mac.devices.audit.entries)".contains("from the"))
        #expect(world.ends(of: "setClipboard").last?["size"] == AuditValue(14))
    }

    // MARK: - Terminals

    private var shellCommands: @Sendable (GuestCommand) -> Bool { { $0.arguments.first == "/bin/sh" } }

    @Test func aTerminalPutsTheDevicesKeyIn() async throws {
        let world = try await World()
        world.guest[file: VirtualMachineSSHFiles.hostKey] = Data(FakeSSHKeys.line(1).utf8)
        let line = Self.deviceKey()
        guard case .terminal(let terminal) = try await world.terminal(line) else {
            Issue.record("no terminal")
            return
        }
        let (first, name) = (try FakeSSHKeys.ed25519(1).line, terminal.userName)
        #expect(name == "me" && terminal.hostKeys == [first])
        let command = try #require(world.guest.commands.last(where: shellCommands))
        #expect(command.user == "me")
        #expect(command.standardInput == Data("\(line) \(world.mac.phone.id.rawValue)\n".utf8))
        #expect(
            world.mac.devices.store.book.terminalKeys == [
                DeviceTerminalKey(device: world.mac.phone.id, machine: world.id, user: "me")
            ])

        // Told of its end once, and once more by a helper that says it twice.
        for _ in 0..<2 { _ = try await world.mac.calls.answer(.terminalClosed(terminal.id)) }
        let sessions = world.mac.devices.audit.entries.compactMap { entry in
            if case .session(_, let opened, let detail) = entry, detail["terminal"] != nil { opened } else { nil }
        }
        #expect(sessions == [true, false])
    }

    @Test(arguments: ["", "ssh-ed25519 AAAA", "command=\"/bin/sh\" ecdsa-sha2-nistp256 AAAA"])
    func aKeyThatIsNoneIsRefused(_ line: String) async throws {
        let world = try await World()
        guard case .problem(let problem) = try await world.terminal(line) else {
            Issue.record("taken: \(line)")
            return
        }
        #expect(problem.code == .invalidRequest && !world.guest.commands.contains(where: shellCommands))
    }

    @Test func aDeviceHasFourTerminals() async throws {
        let world = try await World()
        world.guest[file: VirtualMachineSSHFiles.hostKey] = Data(FakeSSHKeys.line(1).utf8)
        var last: UUID?
        for _ in 0..<DeviceTerminals.mostPerDevice {
            guard case .terminal(let terminal) = try await world.terminal(Self.deviceKey()) else {
                Issue.record("no terminal")
                return
            }
            last = terminal.id
        }
        guard case .problem(let problem) = try await world.terminal(Self.deviceKey()) else {
            Issue.record("a fifth terminal")
            return
        }
        #expect(problem.code == .tooManyTerminals)
        _ = try await world.mac.calls.answer(.terminalClosed(try #require(last)))
        guard case .terminal = try await world.terminal(Self.deviceKey()) else {
            Issue.record("none after one closed")
            return
        }
    }

    @Test func newHostKeysArePinnedOnlyAsShown() async throws {
        let world = try await World()
        world.guest[file: VirtualMachineSSHFiles.hostKey] = Data(FakeSSHKeys.line(1).utf8)
        _ = try await world.terminal(Self.deviceKey())
        world.guest[file: VirtualMachineSSHFiles.hostKey] = Data(FakeSSHKeys.line(2).utf8)
        let commands = world.guest.commands.count(where: shellCommands)
        guard case .problem(let problem) = try await world.terminal(Self.deviceKey()) else {
            Issue.record("another machine's keys were taken")
            return
        }
        let new = try FakeSSHKeys.ed25519(2).fingerprint
        #expect(problem.code == .hostKeyChanged && problem.fingerprints == [new])
        #expect(world.guest.commands.count(where: shellCommands) == commands, "no key goes to another machine")

        func accept(_ fingerprint: String) async throws {
            _ = try await world.mac.client.acceptHostKeys(
                path: .init(machineId: world.path), headers: .init(idempotencyKey: MachineContractTests.key()),
                body: .json(.init(fingerprints: [fingerprint]))
            ).noContent
        }
        #expect(await code { try await accept("SHA256:other") } == .changedSinceShown)
        try await accept(new)
        guard case .terminal(let terminal) = try await world.terminal(Self.deviceKey()) else {
            Issue.record("no terminal with the pinned keys")
            return
        }
        let line = try FakeSSHKeys.ed25519(2).line
        #expect(terminal.hostKeys == [line])
    }

    @Test func aRemovedDevicesKeyComesOut() async throws {
        let world = try await World()
        world.guest[file: VirtualMachineSSHFiles.hostKey] = Data(FakeSSHKeys.line(1).utf8)
        _ = try await world.terminal(Self.deviceKey())
        // The guest can't take it out yet.
        world.guest.responder = { _ in GuestCommandResult(exitCode: 1) }
        _ = try await world.mac.devices.access.removePairedDevice(world.mac.phone.id)
        let mark = Data("\(world.mac.phone.id.rawValue)\n".utf8)
        try await eventually { world.guest.commands.contains { $0.standardInput == mark && $0.user == "me" } }
        #expect(world.mac.devices.store.book.terminalKeys.count == 1, "kept until it is out")
        world.guest.responder = { _ in GuestCommandResult(exitCode: 0) }
        try await world.mac.supervisor.record(.agentConnected(agent: "osmates-agent 1.0"), for: world.id)
        try await eventually { world.mac.devices.store.book.terminalKeys.isEmpty }
    }
}

private enum VirtualMachineSSHFiles {
    static let hostKey = "/etc/ssh/ssh_host_ed25519_key.pub"
}

@Suite struct ByteRangeTests {
    @Test(
        arguments: [
            ("bytes=0-4", 0..<5), ("bytes=5-", 5..<10), ("bytes=-3", 7..<10), ("bytes=2-99", 2..<10),
            ("bytes=-99", 0..<10), ("bytes=5-2", nil), ("bytes=0-1,3-4", nil), ("items=0-1", nil), ("bytes=-", nil),
            ("bytes=99999999999999999999-", nil),
        ] as [(String, Range<UInt64>?)])
    func readsOneRange(_ field: String, _ expected: Range<UInt64>?) throws {
        #expect(try ByteRange.asked(field, ifRange: nil, tag: "\"a\"", size: 10) == expected)
    }

    @Test(arguments: ["bytes=10-", "bytes=10-12", "bytes=-0"]) func refusesARangePastTheEnd(_ field: String) {
        #expect(throws: ProblemError.self) {
            try ByteRange.asked(field, ifRange: nil, tag: "\"a\"", size: 10)
        }
    }

    @Test func aGuestsNameStaysInItsField() {
        let name = RemoteOperations.disposition("a\"; b\r\nX: ệ.txt")
        #expect(name == "attachment; filename*=UTF-8''a%22%3B%20b%0D%0AX%3A%20%E1%BB%87.txt")
    }
}
