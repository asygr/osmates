import Foundation
import OSMatesApplication
import OSMatesDomain
import OSMatesTesting
import Testing

@testable import OSMatesPlatform

// A copy's place on the Mac is decided by what exists, resolved, so that a link cannot lead it outside an allowed folder
// (ADR-0077 point 6).
@Suite(.timeLimit(.minutes(1))) struct HostPathTests {
    let root: URL
    let files = HostFiles()

    init() throws {
        let made = FileManager.default.temporaryDirectory.appending(path: "osmates-host-paths-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: made.appending(path: "allowed"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: made.appending(path: "outside"), withIntermediateDirectories: true)
        // The temporary folder is under /var, which is /private/var resolved.
        root = URL(filePath: try #require(realpath(made.path, nil).map { String(cString: $0) }))
    }

    var allowed: String { root.appending(path: "allowed").path }

    @Test func aNewFileInsideIsInside() throws {
        let path = try files.resolve(allowed + "/new.txt")
        #expect(path.existing == allowed && path.missing == ["new.txt"])
        #expect(files.contains(allowed, path.existing))
        try? FileManager.default.removeItem(at: root)
    }

    @Test func aNewNestedPathIsInside() throws {
        let path = try files.resolve(allowed + "/a/b/new.txt")
        #expect(path.existing == allowed && path.missing == ["a", "b", "new.txt"])
        #expect(path.path == allowed + "/a/b/new.txt")
        try? FileManager.default.removeItem(at: root)
    }

    // `contains` knows only what exists, so a new item counts by the folder it goes in.
    @Test func aFolderAllowedOnPurposeCoversANewItemInIt() async throws {
        let processes = FakeProcessMonitor()
        let identities = FakeCodeIdentity()
        processes.run(300, startedAt: Date(timeIntervalSince1970: 300), parent: 1)
        processes.run(500, startedAt: Date(timeIntervalSince1970: 500), parent: 300)
        let claude = FakeCodeIdentity.team(
            "/usr/local/bin/claude", identifier: "claude", team: "T", organization: "Anthropic PBC")
        identities.sign(try #require(processes.owner(300)), as: claude)
        identities.sign(file: claude.executable, as: claude)
        identities.sign(try #require(processes.owner(500)), as: FakeCodeIdentity.commandLine)
        let access = AgentAccess(
            store: FakePermissionStore(), identities: identities, processes: processes,
            presenter: FakeApprovalPresenter(), files: files, library: .fake(store: FakeMachineStore()),
            commandLineIdentifier: FakeCodeIdentity.commandLineIdentifier, home: allowed)
        let session = try await access.openSession(
            AgentSessionHello(processIdentifier: 500, kind: .mcp(profile: .full, reportedName: nil))
        ).session
        let place = try access.place(of: allowed + "/new.txt", .into)
        #expect(place == .file(path: allowed + "/new.txt", access: .into))
        await #expect(throws: ServiceError.self) {
            try await access.authorize([.copy(.into, place)], for: session)
        }
        _ = try await access.grant(
            GrantRequest(client: claude.executable, target: .folder(path: allowed, access: .into), duration: .day))
        #expect(try await access.authorize([.copy(.into, place)], for: session).isEmpty)
        try? FileManager.default.removeItem(at: root)
    }

    // A home by the data volume's own path, which realpath keeps.
    @Test func theHomeFolderIsWideByEveryPath() {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let personal = PersonalFolders(home: files.volumePath(home), volumes: files.volumePath("/Volumes"))
        for path in ["/", "/Users", home, "/System", "/System/Volumes/Data" + home, home + "/Library", "/Volumes"] {
            #expect(personal.isWide(files.volumePath(path)), "\(path)")
        }
        #expect(!personal.isWide(files.volumePath(home + "/Downloads")))
        #expect(!personal.isWide(files.volumePath("/Applications")))
    }

    @Test func dotDotIsRefused() throws {
        #expect(throws: HostFileError.self) { try files.resolve(allowed + "/missing/../../outside/x") }
        #expect(throws: HostFileError.self) { try files.resolve(allowed + "/missing/./x") }
        try? FileManager.default.removeItem(at: root)
    }

    @Test func aLinkOutIsOutside() throws {
        try FileManager.default.createSymbolicLink(
            atPath: allowed + "/link", withDestinationPath: root.appending(path: "outside").path)
        let path = try files.resolve(allowed + "/link/new.txt")
        #expect(path.existing == root.appending(path: "outside").path)
        #expect(!files.contains(allowed, path.existing))
        try? FileManager.default.removeItem(at: root)
    }

    @Test func createFileMakesMissingFolders() async throws {
        let sink = try files.createFile(allowed + "/a/b/new.txt")
        try await sink.write(Data("hi".utf8))
        _ = try await sink.finish()
        #expect(try Data(contentsOf: URL(filePath: allowed + "/a/b/new.txt")) == Data("hi".utf8))
        try? FileManager.default.removeItem(at: root)
    }

    @Test func aLinkInPlaceOfAMissingFolderIsRefused() throws {
        try FileManager.default.createSymbolicLink(
            atPath: allowed + "/dangling", withDestinationPath: root.appending(path: "nowhere").path)
        #expect(throws: HostFileError.self) { try files.createFile(allowed + "/dangling/new.txt") }
        #expect(!FileManager.default.fileExists(atPath: root.appending(path: "nowhere").path))
        try? FileManager.default.removeItem(at: root)
    }

    // A guest may put a link in place of a shared folder's subfolder after the copy was allowed: the write refuses it.
    @Test func aFolderSwappedForALinkIsRefused() async throws {
        let outside = root.appending(path: "outside").path
        try FileManager.default.createSymbolicLink(atPath: allowed + "/sub", withDestinationPath: outside)

        #expect(throws: HostFileError.self) { try files.createFile(allowed + "/sub/new.txt") }
        #expect(throws: HostFileError.self) { try files.extractFromGuest(into: allowed + "/sub/unpacked", .tree) }
        #expect(throws: HostFileError.self) { try files.createFile(allowed + "/sub/deeper/new.txt") }
        #expect(try FileManager.default.contentsOfDirectory(atPath: outside).isEmpty)
        try Data("secret".utf8).write(to: URL(filePath: outside + "/secret.txt"))
        #expect(throws: HostFileError.self) { try files.openFile(allowed + "/sub/secret.txt") }
        #expect(throws: HostFileError.self) {
            try files.archive(allowed + "/sub/secret.txt", as: "x", keepingHardLinks: true)
        }
        try? FileManager.default.removeItem(at: root)
    }

    @Test func aFileTakesItsPlaceOnlyOnceComplete() async throws {
        let sink = try files.createFile(allowed + "/done.txt")
        try await sink.write(Data("part".utf8))
        #expect(!FileManager.default.fileExists(atPath: allowed + "/done.txt"))
        _ = try await sink.finish()
        #expect(try FileManager.default.contentsOfDirectory(atPath: allowed) == ["done.txt"])

        let cancelled = try files.createFile(allowed + "/gone.txt")
        await cancelled.cancel()
        #expect(try FileManager.default.contentsOfDirectory(atPath: allowed) == ["done.txt"])
        try? FileManager.default.removeItem(at: root)
    }

    @Test func aHandedFileIsFoundByItsDescriptor() throws {
        let file = root.appending(path: "allowed/media.iso")
        try Data("iso".utf8).write(to: file)
        let handle = try FileHandle(forReadingFrom: file)
        #expect(files.path(of: HandedFile(handle: handle, name: "media.iso")) == file.path)
        try? FileManager.default.removeItem(at: root)
    }

    // An ISO opened through a link is the file it leads to, which the person approves (ADR-0047).
    @Test func aFileHandedThroughALinkIsTheFileItLeadsTo() throws {
        let file = root.appending(path: "outside/Win11_25H2_English_Arm64.iso")
        try Data("iso".utf8).write(to: file)
        let link = root.appending(path: "allowed/win.iso")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)
        let handle = try FileHandle(forReadingFrom: link)
        #expect(files.path(of: HandedFile(handle: handle, name: "win.iso")) == file.path)
        try? FileManager.default.removeItem(at: root)
    }
}
