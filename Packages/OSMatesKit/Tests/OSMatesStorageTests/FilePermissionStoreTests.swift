import Foundation
import OSMatesDomain
import Testing

@testable import OSMatesStorage

@Suite struct FilePermissionStoreTests {
    let folder = FileManager.default.temporaryDirectory.appending(path: "osmates-permissions-\(UUID().uuidString)")
    var store: FilePermissionStore { FilePermissionStore(file: folder.appending(path: "OSMates/Permissions.json")) }

    let client = AgentClient(
        key: "identifier \"com.anthropic.claude-code\"", kind: .team, name: "claude-code", organization: "Anthropic PBC"
    )

    func book(sessionGrant: Bool = false) throws -> PermissionBook {
        let now = Date(timeIntervalSince1970: 2_000_000_000)
        var book = PermissionBook()
        book.saw(client, at: now)
        book.grants.append(try PermissionGrant(to: client, on: .machine(VirtualMachineID()), for: .day, at: now))
        if sessionGrant {
            let session = AgentSessionID.process(MachineOwner(processIdentifier: 5, startedAt: now))
            book.grants.append(
                try PermissionGrant(to: client, on: .newMachines, for: .session, session: session, at: now))
        }
        return book
    }

    @Test func roundTrips() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let saved = try book()
        try store.save(saved)
        #expect(try store.load() == saved)
    }

    @Test func writesAtomically() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        try store.save(book())
        try store.save(PermissionBook())
        let files = try FileManager.default.contentsOfDirectory(atPath: store.file.deletingLastPathComponent().path)
        #expect(files == ["Permissions.json"])
        #expect(try store.load() == PermissionBook())
    }

    @Test func anUnknownFileGrantsNothing() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(
            at: store.file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(#"{"version": 2, "clients": [], "grants": []}"#.utf8).write(to: store.file)
        #expect(try store.load() == PermissionBook())
    }

    @Test func startsEmpty() throws {
        #expect(try store.load() == PermissionBook())
    }

    @Test func neverWritesSessionGrants() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        try store.save(book(sessionGrant: true))
        let text = try String(contentsOf: store.file, encoding: .utf8)
        #expect(!text.contains("newMachines"))
        #expect(try store.load().grants.count == 1)
    }
}
