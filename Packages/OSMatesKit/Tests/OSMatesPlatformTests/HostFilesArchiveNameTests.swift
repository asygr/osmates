import Foundation
import OSMatesApplication
import OSMatesDomain
import Testing

@testable import OSMatesPlatform

// No name reaches bsdtar as an option, an archive to copy in or a folder to change to.
extension HostFilesFromGuestTests {
    static let secret = Data("outside the folder".utf8)

    // A folder named as tar's option to pack the paths a file lists, beside a list that names a file outside it.
    func plantFilesFromList() throws -> URL {
        try Self.secret.write(to: try folder("outside").appending(path: "secret.txt"))
        try write(root.appending(path: "outside/secret.txt").path + "\n", to: "src/list")
        try write("a", to: "src/--files-from=list/a.txt")
        return root.appending(path: "src/--files-from=list")
    }

    // Its entries as bsdtar lists them, and its bytes.
    func listing(_ archive: any HostByteSource) async throws -> (entries: [String], bytes: Data) {
        var bytes = Data()
        while let data = try await archive.read(upTo: 65536) {
            bytes.append(data)
        }
        _ = try await archive.finish()
        let list = Process()
        list.executableURL = URL(filePath: "/usr/bin/tar")
        let archive = root.appending(path: "\(UUID().uuidString).tar")
        try bytes.write(to: archive)
        list.arguments = ["-t", "-f", archive.path]
        list.environment = ["LC_ALL": "en_US.UTF-8"]
        let output = Pipe()
        list.standardOutput = output
        try list.run()
        let names = output.fileHandleForReading.readDataToEndOfFile()
        list.waitUntilExit()
        try #require(list.terminationStatus == 0)
        return (String(decoding: names, as: UTF8.self).split(separator: "\n").map(String.init).sorted(), bytes)
    }

    @Test func archivesAFolderNamedLikeAnOptionAsItself() async throws {
        defer { cleanUp() }
        let folder = try plantFilesFromList()

        for name in ["--files-from=list", "proj"] {
            let (entries, bytes) = try await listing(try files.archive(folder.path, as: name, keepingHardLinks: true))
            #expect(entries == ["\(name)/", "\(name)/a.txt"])
            #expect(bytes.range(of: Self.secret) == nil)
        }
    }

    // bsdtar's patterns are POSIX basic expressions: \( would group. Its listing writes a backslash as two.
    @Test func renamesAFolderWhoseNameHoldsPatternCharacters() async throws {
        defer { cleanUp() }
        let original = #"a(1){2}+?|.*[x]^$\b"#
        try write("a", to: "src/\(original)/a.txt")
        let folder = root.appending(path: "src/\(original)").path

        let renamed = try await listing(try files.archive(folder, as: "proj", keepingHardLinks: true))
        try await unpack(
            try files.archive(folder, as: original, keepingHardLinks: true), into: root.appending(path: "kept").path)

        #expect(renamed.entries == ["proj/", "proj/a.txt"])
        #expect(try files.contents(of: root.appending(path: "kept").path) == [original])
        #expect(try files.contents(of: root.appending(path: "kept/\(original)").path) == ["a.txt"])
    }

    @Test func archivesItemsNamedLikeOptionsAsThemselves() async throws {
        defer { cleanUp() }
        let folder = try plantFilesFromList()
        try write("c", to: "src/-C")
        try write("at", to: "src/@x.tar")
        try GuestCopyFixtures.tar(["-C", root.appending(path: "outside").path, "secret.txt"])
            .write(to: root.appending(path: "src/x.tar"))
        let items = [folder.path, root.appending(path: "src/-C").path, root.appending(path: "src/@x.tar").path]

        let (entries, bytes) = try await listing(try files.archive(items: items, under: "n", keepingLinks: true))

        #expect(entries == ["n/--files-from=list/", "n/--files-from=list/a.txt", "n/-C", "n/@x.tar"])
        #expect(bytes.range(of: Self.secret) == nil)
    }

    // A person may pull a folder so named: it lands as itself and goes back as itself.
    @Test func aPulledFolderNamedLikeAnOptionGoesBackAsItself() async throws {
        defer { cleanUp() }
        try write("a", to: "guest/a.txt")
        try Self.secret.write(to: try folder("outside").appending(path: "secret.txt"))
        try write(root.appending(path: "outside/secret.txt").path + "\n", to: "mac/list")
        let pulled = root.appending(path: "mac/--files-from=list")
        try await extract(try stream(of: "guest"), into: pulled)

        let (entries, bytes) = try await listing(try files.archive(pulled.path, as: "copy", keepingHardLinks: true))

        #expect(entries == ["copy/", "copy/a.txt"])
        #expect(bytes.range(of: Self.secret) == nil)
    }

    // bsdtar lets nothing escape the substitutions' delimiter.
    @Test func refusesANameHoldingTheDelimiter() throws {
        defer { cleanUp() }
        let odd = try folder("src/a\u{1}b")
        let plain = try folder("src/c")

        #expect(throws: HostFileError.self) { try files.archive(odd.path, as: "proj", keepingHardLinks: true) }
        #expect(throws: HostFileError.self) { try files.archive(plain.path, as: "x\u{1}R", keepingHardLinks: true) }
    }

    @Test func archivesItemsWithAnyCharactersInTheirNames() async throws {
        defer { cleanUp() }
        let name = "#a b\\c=\u{1}\n(1)/Ảnh 😀*.txt"
        try write("a", to: "src/\(name)")
        let item = root.appending(path: "src").path + "/#a b\\c=\u{1}\n(1)"

        try await unpack(
            try files.archive(items: [item + "/"], under: "n", keepingLinks: true),
            into: root.appending(path: "out").path)

        #expect(try String(contentsOfFile: root.path + "/out/n/" + name, encoding: .utf8) == "a")
    }

    // ustar holds 100 bytes of ASCII, or 155 more before a slash; the rest goes in pax records.
    @Test func archivesNamesAndTargetsOfAnyLength() async throws {
        defer { cleanUp() }
        let long = String(repeating: "l", count: 200)
        let deep = [String](repeating: String(repeating: "p", count: 60), count: 8).joined(separator: "/")
        let split = String(repeating: "s", count: 60) + "/" + String(repeating: "t", count: 90)
        for name in [long, deep + "/Ảnh.txt", split] {
            try write(name, to: "src/" + name)
        }
        let target = "đích " + long
        try FileManager.default.createSymbolicLink(atPath: root.path + "/src/link", withDestinationPath: target)

        try await unpack(
            try files.archive(items: [root.path + "/src"], under: "n", keepingLinks: true),
            into: root.appending(path: "out").path)

        for name in [long, deep + "/Ảnh.txt", split] {
            #expect(try String(contentsOfFile: root.path + "/out/n/src/" + name, encoding: .utf8) == name)
        }
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: root.path + "/out/n/src/link") == target)
    }

    // A guest can do so in a shared folder while the Mac packs it.
    @Test(arguments: [true, false]) func aLinkPutInAFilesPlaceLeadsNowhere(keepingLinks: Bool) async throws {
        defer { cleanUp() }
        try Self.secret.write(to: try folder("outside").appending(path: "secret.txt"))
        try write("a", to: "src/file")
        try write("b", to: "src/folder/secret.txt")
        let source = root.appending(path: "src").path
        let archive = try files.archive(items: [source], under: "n", keepingLinks: keepingLinks)
        // The first entry alone.
        var bytes = try #require(try await archive.read(upTo: 512))

        for (name, target) in [("file", "/outside/secret.txt"), ("folder", "/outside")] {
            try FileManager.default.removeItem(atPath: source + "/" + name)
            try FileManager.default.createSymbolicLink(
                atPath: source + "/" + name, withDestinationPath: root.path + target)
        }
        while let data = try await archive.read(upTo: 65536) {
            bytes.append(data)
        }

        #expect(bytes.range(of: Data("ustar".utf8)) != nil)
        #expect(bytes.range(of: Self.secret) == nil)
    }

    // A hard link is a file, of which bsdtar's own walk would write the second as a link to the first.
    @Test func leavesSymbolicLinksOutAndHardLinksIn() async throws {
        defer { cleanUp() }
        let manager = FileManager.default
        try Self.secret.write(to: try folder("outside").appending(path: "secret.txt"))
        try write("a", to: "src/app/a.txt")
        try manager.linkItem(
            at: root.appending(path: "src/app/a.txt"), to: root.appending(path: "src/app/b.txt"))
        for (link, target) in [
            ("src/app/gone", "nowhere"), ("src/app/out", "../../outside"), ("src/only/z", "z"), ("src/chosen", "app"),
        ] {
            let url = root.appending(path: link)
            try manager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try manager.createSymbolicLink(atPath: url.path, withDestinationPath: target)
        }
        let items = ["app", "only", "chosen"].map { root.appending(path: "src/\($0)").path }

        let (entries, bytes) = try await listing(try files.archive(items: items, under: "n", keepingLinks: false))
        try await unpack(
            try files.archive(items: items, under: "n", keepingLinks: true), into: root.appending(path: "kept").path)

        #expect(entries == ["n/app/", "n/app/a.txt", "n/app/b.txt", "n/only/"])
        #expect(bytes.range(of: Self.secret) == nil)
        let kept = root.appending(path: "kept/n").path
        #expect(try manager.destinationOfSymbolicLink(atPath: kept + "/app/out") == "../../outside")
        #expect(try manager.destinationOfSymbolicLink(atPath: kept + "/chosen") == "app")
        #expect(try String(contentsOfFile: kept + "/app/b.txt", encoding: .utf8) == "a")
        #expect(
            try manager.attributesOfItem(atPath: kept + "/app/b.txt")[.referenceCount] as? Int == 1,
            "a file of its own")

        let app = try #require(try files.item(at: items[0]))
        #expect(app.count == 5 && app.size == 2)
        #expect(app.links == SymbolicLinks(["app/gone", "app/out"]))
        #expect(try files.item(at: items[2])?.isLink == true)
    }

    // For Windows, whose agent unpacks no hard link; elsewhere the guest's tar makes the link again.
    @Test(arguments: [true, false]) func archivesAFoldersHardLinks(kept: Bool) async throws {
        defer { cleanUp() }
        let name = "#a b\\=\n(1)"
        try write("a", to: "src/\(name)/in/a.txt")
        let folder = root.path + "/src/" + name
        try FileManager.default.linkItem(atPath: folder + "/in/a.txt", toPath: folder + "/b.txt")
        try FileManager.default.createSymbolicLink(atPath: folder + "/link", withDestinationPath: "b.txt")
        let out = root.appending(path: "out").path

        try await unpack(try files.archive(folder, as: "my proj", keepingHardLinks: kept), into: out)

        #expect(try files.contents(of: out) == ["my proj"])
        #expect(try String(contentsOfFile: out + "/my proj/in/a.txt", encoding: .utf8) == "a")
        #expect(try String(contentsOfFile: out + "/my proj/b.txt", encoding: .utf8) == "a")
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: out + "/my proj/link") == "b.txt")
        let links = try FileManager.default.attributesOfItem(atPath: out + "/my proj/b.txt")[.referenceCount] as? Int
        #expect(links == (kept ? 2 : 1))
    }

    @Test func refusesAPipe() async throws {
        defer { cleanUp() }
        let item = try folder("src")
        try #require(mkfifo(item.appending(path: "pipe").path, 0o600) == 0)

        let archive = try files.archive(items: [item.path], under: "n", keepingLinks: true)
        await #expect(throws: HostFileError.self) {
            while try await archive.read(upTo: 65536) != nil {}
        }
    }
}
