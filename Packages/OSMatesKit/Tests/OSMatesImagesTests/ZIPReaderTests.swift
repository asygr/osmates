import Foundation
import OSMatesDomain
import Testing

@testable import OSMatesImages

@Suite(.timeLimit(.minutes(1))) struct ZIPReaderTests {
    typealias File = ZIPFixture.File

    static let text = Data("some text, some text, some text".utf8)
    static let large = AndroidFixture.filler(3 << 20, 7)

    func reading<Value>(_ data: Data, _ body: (ZIPReader) throws -> Value) throws -> Value {
        let file = FileManager.default.temporaryDirectory.appending(path: "osmates-zip-\(UUID().uuidString)")
        try data.write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        return try body(ZIPReader(ImageInput(handle)))
    }

    func contents(_ data: Data) throws -> [String: Data] {
        try reading(data) { try Self.contents(of: $0) }
    }

    static func contents(of zip: ZIPReader) throws -> [String: Data] {
        try zip.entries.mapValues { entry in
            let source = try zip.source(of: entry)
            var content = Data()
            while let piece = try source.read(upTo: 100_000) { content += piece }
            return content
        }
    }

    func expect(_ problem: ZIPProblem, _ data: Data, _ comment: Comment? = nil) {
        #expect(throws: problem, comment) { try contents(data) }
    }

    @Test(arguments: [false, true]) func readsStoredAndDeflatedFiles(isZIP64: Bool) throws {
        var described = File("c.bin", Self.large)
        described.flags = 8
        let files = [
            File("a.txt", Self.text), File("b/b.bin", Self.large, deflated: false), described, File("d", Data()),
        ]
        for comment in [Data(), Data("PK\u{5}\u{6} a comment".utf8)] {
            let zip = ZIPFixture(files: files, isZIP64: isZIP64, comment: comment).data()
            #expect(try contents(zip) == ["a.txt": Self.text, "b/b.bin": Self.large, "c.bin": Self.large, "d": Data()])
        }
        #expect(try contents(ZIPFixture(files: [], isZIP64: isZIP64).data()) == [:])
    }

    @Test(arguments: [false, true]) func refusesEveryTruncation(isZIP64: Bool) {
        let zip = ZIPFixture(files: [File("a.txt", Self.text), File("b", Self.text)], isZIP64: isZIP64).data()
        for length in 0..<zip.count {
            #expect(throws: ZIPProblem.self, "\(length)") { try contents(Data(zip.prefix(length))) }
        }
        expect(.truncated, Data(zip.dropLast(1)))
        expect(.notAnArchive, Data("not a zip, but as long as one is".utf8))
    }

    // No byte of the archive's records makes it trap, whatever it becomes. In one file, as there are thousands.
    @Test(arguments: [false, true]) func survivesEveryChangedByte(isZIP64: Bool) throws {
        let files = [File("a.txt", Self.text), File("b", Self.text)]
        let zip = ZIPFixture(files: files, isZIP64: isZIP64).data()
        let file = FileManager.default.temporaryDirectory.appending(path: "osmates-zip-\(UUID().uuidString)")
        try zip.write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let handle = try FileHandle(forUpdating: file)
        defer { try? handle.close() }
        for offset in zip.indices {
            for value in [0, 1, 0x7F, 0xFF, zip[offset]] {
                try #require(pwrite(handle.fileDescriptor, [value], 1, off_t(offset)) == 1)
                _ = try? Self.contents(of: ZIPReader(ImageInput(handle)))
            }
        }
        #expect(try Self.contents(of: ZIPReader(ImageInput(handle))) == ["a.txt": Self.text, "b": Self.text])
    }

    @Test(arguments: [
        "../a", "a/../../b", "/etc/passwd", "a/..", "./a", "a\\b", "C:a", "a\u{0}b", "a\nb", "",
        String(repeating: "a", count: 256),
    ])
    func refusesPathTricks(_ name: String) {
        expect(.unsafeName, ZIPFixture(files: [File(name, Self.text)]).data())
    }

    @Test func refusesNamesThatDisagreeOrRepeat() {
        var file = File("a.txt", Self.text)
        file.directoryName = "b.txt"
        expect(.malformed, ZIPFixture(files: [file]).data())
        expect(.duplicateName, ZIPFixture(files: [File("a", Self.text), File("a", Self.text)]).data())
        expect(.duplicateName, ZIPFixture(files: [File("boot.img", Self.text), File("BOOT.img", Self.text)]).data())
    }

    // Two entries over one file's bytes, and one whose data runs into the next file or the directory.
    @Test func refusesSharedBytes() {
        var second = File("a", Self.text)
        second.offset = 0
        var quoted = ZIPFixture(files: [File("a", Self.text), second]).data()
        // Its directory name differs, so its local header no longer agrees.
        if let last = quoted.lastIndex(of: UInt8(ascii: "a")) { quoted[last] = UInt8(ascii: "b") }
        #expect(throws: ZIPProblem.self) { try contents(quoted) }

        let inner = ZIPFixture(files: [File("in", Self.text, deflated: false)]).data()
        let outer = File("out", inner, deflated: false)
        var pointing = File("in", Self.text, deflated: false)
        pointing.offset = 30 + 3
        expect(.overlapping, ZIPFixture(files: [outer, pointing]).data())

        var long = File("a", Self.text, deflated: false)
        long.stored += Data(count: 10_000)
        long.size = UInt64(long.stored.count)
        let zip = ZIPFixture(files: [long]).data()
        var cut = Data(zip.prefix(100)) + Data(zip.dropFirst(31 + long.stored.count))
        let start = UInt32(100)
        cut.replaceSubrange(cut.count - 6..<cut.count - 2, with: little(start))
        expect(.malformed, cut)
    }

    @Test func refusesWhatItDoesNotRead() {
        for flags: UInt16 in [1, 0x20, 0x40, 0x2000] {
            var file = File("a", Self.text)
            file.flags = flags
            expect(.unsupported, ZIPFixture(files: [file]).data(), "\(flags)")
        }
        for method: UInt16 in [1, 9, 12, 93, 99] {
            var file = File("a", Self.text)
            file.method = method
            expect(.unsupported, ZIPFixture(files: [file]).data(), "\(method)")
        }
        var split = ZIPFixture(files: [File("a", Self.text)]).data()
        split[split.count - 18] = 1
        expect(.unsupported, split)
    }

    @Test func refusesTooManyFiles() {
        let files = (0...ZIPReader.mostEntries).map { File("f\($0)", Data(), deflated: false) }
        expect(.tooLarge, ZIPFixture(files: files).data())
        #expect(throws: Never.self) { try contents(ZIPFixture(files: Array(files.dropLast())).data()) }
    }

    @Test func refusesContentThatDisagreesWithItsSizeOrChecksum() {
        for deflated in [false, true] {
            var file = File("a", Self.text, deflated: deflated)
            file.checksum ^= 1
            expect(.checksum, ZIPFixture(files: [file]).data())
            for size in [Self.text.count - 1, Self.text.count + 1, 0] {
                file = File("a", Self.text, deflated: deflated)
                file.size = UInt64(size)
                expect(.malformed, ZIPFixture(files: [file]).data(), "\(size)")
            }
        }
        var short = File("a", Self.text)
        short.stored = Data(short.stored.dropLast(3))
        expect(.malformed, ZIPFixture(files: [short]).data())
    }
}
