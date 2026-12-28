import Foundation
import OSMatesDomain
import Testing

@testable import OSMatesImages

typealias Partition = AndroidImage.Partition

@Suite(.timeLimit(.minutes(2))) final class AndroidImageReaderTests {
    let root: URL
    let reader = AndroidImageReader(mode: .inProcess(trusting: AndroidFixture.trusted.digest))

    init() async throws {
        await AndroidFixture.ready.value
        root = FileManager.default.temporaryDirectory.appending(
            path: "osmates-android-image-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    deinit {
        try? FileManager.default.removeItem(at: root)
    }

    static let facts = AndroidImage(
        version: "17", build: "17174557", buildID: "CP4A.261205.010", securityPatch: "2026-12-05", pageSize: 4096)

    func handle(_ data: Data) throws -> FileHandle {
        let file = root.appending(path: "\(UUID().uuidString).zip")
        try data.write(to: file)
        return try FileHandle(forReadingFrom: file)
    }

    func read(_ zip: Data) async throws -> AndroidImageReading {
        let handle = try handle(zip)
        defer { try? handle.close() }
        return try await reader.read(handle)
    }

    func problem(_ zip: Data) async throws -> AndroidImageProblem? {
        if case .unsuitable(let problem) = try await read(zip) { problem } else { nil }
    }

    func problem(_ change: (inout [Partition: Data]) -> Void) async throws -> AndroidImageProblem? {
        var images = AndroidFixture.whole
        change(&images)
        return try await problem(AndroidFixture.zip(images))
    }

    // MARK: - An image

    @Test func readsAnImagesFacts() async throws {
        #expect(try await read(AndroidFixture.zip(AndroidFixture.whole)) == .image(Self.facts))
        #expect(Self.facts.apiLevel == 37)
        #expect(!Self.facts.description.contains("Google"))
        var other = AndroidFixture()
        other.kernelFlags = 0b0100
        #expect(try await read(other.zip()).result().pageSize == 16384)
        other.kernelFlags = 0
        #expect(try await read(other.zip()).result().pageSize == nil)
    }

    @Test func unpacksEachImageWithItsHoles() async throws {
        let images = AndroidFixture.whole
        let input = try handle(AndroidFixture.zip(images))
        defer { try? input.close() }
        try input.seek(toOffset: 7)
        let folder = root.appending(path: "out", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

        let unpacked = try await reader.unpack(input, into: folder, limit: 1 << 30)
        #expect(unpacked.image == Self.facts && unpacked.partitions == Set(Partition.allCases))

        #expect(try input.offset() == 7)
        #expect(
            try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted()
                == Partition.allCases.map(\.fileName).sorted())
        for partition in Partition.allCases where partition != .super {
            #expect(try Data(contentsOf: folder.appending(path: partition.fileName)) == images[partition])
        }
        var system = AndroidFixture.filler(8192, 3) + Data(count: 16384)
        system += Data([Data](repeating: Data([4, 3, 2, 1]), count: 2048).joined()) + Data(count: 4096)
        #expect(try Data(contentsOf: folder.appending(path: "super.img")) == system)
    }

    @Test func deletesTheFolderOfAnImageItRefuses() async throws {
        var fixture = AndroidFixture()
        fixture.type = "user"
        for limit: UInt64 in [1 << 30, 4096] {
            let input = try handle(limit == 4096 ? AndroidFixture.zip(AndroidFixture.whole) : fixture.zip())
            defer { try? input.close() }
            let folder = root.appending(path: "out-\(limit)", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            if limit == 4096 {
                await #expect(throws: ImageError.self) {
                    try await self.reader.unpack(input, into: folder, limit: limit)
                }
            } else {
                await #expect(throws: AndroidImageProblem.otherBuildType("user")) {
                    try await self.reader.unpack(input, into: folder, limit: limit)
                }
            }
            #expect(!FileManager.default.fileExists(atPath: folder.path))
        }
    }

    // MARK: - What verified boot refuses

    @Test(arguments: Partition.allCases) func refusesAZipWithoutAnImage(_ partition: Partition) async throws {
        #expect(try await problem { $0[partition] = nil } == .missing(partition))
    }

    @Test func readsABuildFromBeforeAPartition() async throws {
        let input = try handle(AndroidFixture.zip(AndroidFixture.withoutFirmware))
        defer { try? input.close() }
        let folder = root.appending(path: "out", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

        let unpacked = try await reader.unpack(input, into: folder, limit: 1 << 30)

        #expect(unpacked.image.build == "17000000")
        #expect(unpacked.partitions == Set(Partition.allCases).subtracting([.pvmfw]))
        #expect(!FileManager.default.fileExists(atPath: folder.appending(path: "pvmfw.img").path))
    }

    // By a hash or a chain, in the root's boot data or in a part's.
    @Test func refusesAZipWithoutAnImageItsBootDataNames() async throws {
        let hash = AndroidDescriptor.hash("pvmfw", of: Data([1]))
        for fixture in [
            AndroidFixture(), AndroidFixture(chained: AndroidFixture().chained + ["pvmfw"], hashed: [.vendorBoot]),
            AndroidFixture(hashed: [.vendorBoot], systemDescriptors: [hash]),
        ] {
            #expect(
                try await problem(AndroidFixture.zip(fixture.images().filter { $0.key != .pvmfw })) == .missing(.pvmfw))
        }
    }

    @Test func refusesAnImageItsBootDataDoesNotName() async throws {
        var images = AndroidFixture.withoutFirmware
        images[.pvmfw] = AndroidFixture.whole[.pvmfw]
        #expect(try await problem(AndroidFixture.zip(images)) == .notCovered(.pvmfw))
    }

    @Test(arguments: ["dtbo", "super", "vbmeta"]) func refusesANameItDoesNotCheck(_ name: String) async throws {
        let hash = AndroidDescriptor.hash(name, of: Data([1]))
        for fixture in [
            AndroidFixture(chained: AndroidFixture().chained + [name]), AndroidFixture(systemDescriptors: [hash]),
        ] {
            #expect(try await problem(fixture.zip()) == .notChecked(name))
        }
        #expect(
            try await problem(AndroidFixture(systemDescriptors: [AndroidDescriptor.hash("a/b", of: Data([1]))]).zip())
                == .damagedBootData(.vbmetaSystem))
    }

    // In the bytes the hashes and signatures cover, with the zip's own checksum right again.
    @Test(arguments: Partition.allCases.filter { $0 != .super })
    func refusesAChangedByte(_ partition: Partition) async throws {
        let isBootData = partition.rawValue.hasPrefix("vbmeta")
        for offset in isBootData ? [140, 256, 300, 900, 1000] : [0, 5000, 12_287] {
            #expect(
                try await problem { $0[partition]?[offset] ^= 1 }
                    == (isBootData ? .badSignature(partition) : .changed(partition)), "\(offset)")
        }
    }

    // What only the guest's hashtrees or nothing covers still has the zip's checksum.
    @Test(arguments: Partition.allCases) func refusesAByteThatMissesTheZipsChecksum(_ partition: Partition) async throws
    {
        var image = try #require(AndroidFixture.whole[partition])
        let checksum = CRC32.checksum([UInt8](image))
        image[200] ^= 1
        var file = ZIPFixture.File(partition.fileName, image)
        file.checksum = checksum
        let others = AndroidFixture.whole.filter { $0.key != partition }.map {
            ZIPFixture.File($0.key.fileName, $0.value)
        }
        #expect(try await problem(ZIPFixture(files: others + [file]).data()) == .archive(.checksum))
    }

    @Test(arguments: [Partition.vbmeta, .vbmetaSystem, .vbmetaSystemDLKM, .vbmetaVendorDLKM, .boot, .initBoot])
    func refusesAnotherKeyAndVerificationTurnedOff(_ partition: Partition) async throws {
        var fixture = AndroidFixture()
        fixture.signers[partition] = AndroidFixture.other
        #expect(try await problem(fixture.zip()) == .otherKey(partition))
        for flags: UInt32 in [1, 2] {
            fixture = AndroidFixture()
            fixture.flags[partition] = flags
            #expect(try await problem(fixture.zip()) == .verificationOff(partition))
        }
    }

    @Test func refusesUnsignedAndDamagedBootData() async throws {
        let signer = AndroidFixture.trusted
        #expect(try await problem { $0[.vbmeta] = signer.metadata([], algorithm: 0) } == .unsigned(.vbmeta))
        #expect(try await problem { $0[.vbmeta] = signer.metadata([], algorithm: 5) } == .otherKey(.vbmeta))
        #expect(try await problem { $0[.vbmeta] = Data(count: 4096) } == .damagedBootData(.vbmeta))
        #expect(try await problem { $0[.vbmeta] = Data() } == .damagedBootData(.vbmeta))
        #expect(try await problem { $0[.boot] = Data(count: 65_536) } == .unsigned(.boot))
        #expect(try await problem { $0[.boot] = Data(count: 10) } == .unsigned(.boot))
        // The footer's offset, then its size.
        for offset in [65_536 - 44, 65_536 - 36] {
            #expect(try await problem { $0[.boot]?[offset] = 0xFF } == .damagedBootData(.boot))
        }
        // Each field of the header that says where something is.
        for offset in stride(from: 12, to: 112, by: 8) where offset != 28 {
            let field = offset < 28 ? offset : offset + 4
            #expect(try await problem { $0[.vbmeta]?[field] = 0x80 } != nil, "\(field)")
        }
    }

    @Test func refusesDescriptorsThatLie() async throws {
        let signer = AndroidFixture.trusted
        let property = AndroidDescriptor.property("a", "b")
        var long = property
        long[14] = 0xFF
        let bodies = [
            long, Data(property.dropLast(8)), property + Data(count: 8),
            AndroidDescriptor.descriptor(0, big(UInt64.max) + big(UInt64(1)) + Data(count: 8)),
            AndroidDescriptor.descriptor(9, Data(count: 8)), AndroidDescriptor.descriptor(2, Data(count: 116)),
            AndroidDescriptor.descriptor(1, Data(count: 100)),
            AndroidDescriptor.descriptor(4, Data(repeating: 0xFF, count: 80)),
            AndroidDescriptor.chain("boot", key: AndroidFixture.other.publicKey),
            AndroidDescriptor.property("a", "b") + AndroidDescriptor.property("a", "c"),
            AndroidDescriptor.hash("boot", of: Data([1])) + AndroidDescriptor.hash("boot", of: Data([2])),
            Data([Data](repeating: property, count: 257).joined()),
        ]
        for (index, body) in bodies.enumerated() {
            #expect(try await problem { $0[.vbmeta] = signer.metadata(body) } == .damagedBootData(.vbmeta), "\(index)")
        }
        // A chained part that trusts others, or an image that vouches for another.
        #expect(
            try await problem {
                $0[.vbmetaSystem] = signer.metadata([AndroidDescriptor.chain("x", key: signer.publicKey)])
            }
                == .damagedBootData(.vbmetaSystem))
        var fixture = AndroidFixture()
        fixture.hashed = [.pvmfw]
        #expect(try await problem(fixture.zip()) == .notCovered(.vendorBoot))
        fixture = AndroidFixture()
        fixture.chained.removeAll { $0 == "boot" }
        #expect(try await problem(fixture.zip()) == .notCovered(.boot))
        fixture = AndroidFixture()
        fixture.chained.removeAll { $0 == "vbmeta_system" }
        #expect(try await problem(fixture.zip()) == .notCovered(.vbmetaSystem))
    }

    @Test(arguments: AndroidImageReader.hashtrees) func refusesAPartitionWithoutAHashtree(_ name: String) async throws {
        var fixture = AndroidFixture()
        fixture.hashtrees.removeAll { $0 == name }
        #expect(try await problem(fixture.zip()) == .noHashtree(name))
    }

    @Test(arguments: ["pvmfw", "dtbo"]) func refusesAHashtreeOfAnotherPartition(_ name: String) async throws {
        var fixture = AndroidFixture(hashed: [.vendorBoot])
        fixture.systemDescriptors = [AndroidDescriptor.hashtree(name)]
        #expect(
            try await problem(AndroidFixture.zip(fixture.images().filter { $0.key != .pvmfw })) == .notChecked(name))
    }

    // Before the first build whose parts the boot configuration names.
    @Test func refusesABuildOlderThanTheOldestThatStarts() async throws {
        #expect(try await problem(AndroidFixture(securityPatch: "2026-06-05").zip()) == .tooOld("2026-06-05"))
        let oldest = AndroidFixture(securityPatch: AndroidImage.oldestSecurityPatch)
        #expect(try await problem(oldest.zip()) == nil)
        let explanation = AndroidImageProblem.tooOld("2026-06-05").explanation(creation: nil)
        let words = explanation.problem.description
        #expect(words.contains("2026-06-05") && words.contains(AndroidImage.oldestSecurityPatch))
        #expect(explanation.suggestion?.contains("newest build") == true)
    }

    @Test func refusesOtherAndMixedBuilds() async throws {
        func problem(_ change: (inout AndroidFixture) -> Void) async throws -> AndroidImageProblem? {
            var fixture = AndroidFixture()
            change(&fixture)
            return try await self.problem(fixture.zip())
        }
        #expect(try await problem { $0.product = "aosp_cf_x86_64_phone" } == .otherProduct("aosp_cf_x86_64_phone"))
        #expect(try await problem { $0.type = "user" } == .otherBuildType("user"))
        #expect(try await problem { $0.version = "18" } == .unknownVersion("18"))
        #expect(try await problem { $0.version = "16" } == .unknownVersion("16"))
        #expect(try await problem { $0.product = "a<b>" } == .missingFact)
        #expect(try await problem { $0.securityPatch = "soon" } == .missingFact)
        let other = AndroidFixture(build: "17174558")
        #expect(
            try await problem { $0.extraProperties = [("com.android.build.odm.fingerprint", other.fingerprint())] }
                == .mixedBuilds)
        #expect(
            try await problem { $0.extraProperties = [("com.android.build.odm.os_version", "16")] } == .mixedBuilds)
        // Each part whole and signed, from two builds.
        #expect(try await self.problem { $0[.boot] = other.images()[.boot] } == .mixedBuilds)
        let old = AndroidFixture(build: "17174558").images()
        #expect(try await self.problem { $0[.vbmetaSystem] = old[.vbmetaSystem] } == .mixedBuilds)
    }

    // MARK: - Sparse images

    @Test func refusesDamagedSparseImages() async throws {
        let raw = AndroidFixture.filler(4096, 1)
        let damaged = [
            AndroidFixture.sparse([.raw(raw)], blocks: 2), AndroidFixture.sparse([.raw(raw), .raw(raw)], blocks: 1),
            AndroidFixture.sparse([.other(0xCAC1, 2, raw)]), AndroidFixture.sparse([.other(0xCAC2, 1, Data())]),
            AndroidFixture.sparse([.other(0xCAC3, 1, raw)]), AndroidFixture.sparse([.other(0xCAC4, 1, Data(count: 4))]),
            AndroidFixture.sparse([.other(0xCAC5, 1, Data())]), AndroidFixture.sparse([.raw(raw)]) + Data(count: 1),
            Data(AndroidFixture.sparse([.raw(raw)]).dropLast(1)), Data(AndroidFixture.sparse([.raw(raw)]).prefix(20)),
            Data(),
        ]
        for (index, image) in damaged.enumerated() {
            #expect(try await problem { $0[.super] = image } == .damagedImage(.super), "\(index)")
        }
        for (offset, value) in [(4, UInt8(2)), (8, 27), (10, 11), (13, 0), (15, 0xFF)] {
            var image = AndroidFixture.sparse([.raw(raw)])
            image[offset] = value
            #expect(try await problem { $0[.super] = image } == .damagedImage(.super), "\(offset)")
        }
        // A checksum chunk is passed over, and an image may be raw.
        #expect(
            try await problem { $0[.super] = AndroidFixture.sparse([.raw(raw), .other(0xCAC4, 0, Data(count: 4))]) }
                == nil)
        #expect(try await problem { $0[.super] = raw } == nil)
    }

    // MARK: - Bombs

    @Test func refusesWhatExpandsPastItsBounds() async throws {
        let blocks = UInt32(AndroidImageReader.largestLargeImage / 4096)
        #expect(
            try await problem { $0[.super] = AndroidFixture.sparse([.skip(blocks + 1)]) } == .tooLarge(.super))
        // A small file that asks for 16 GiB of written blocks stops at the room it has.
        var images = AndroidFixture.whole
        images[.super] = AndroidFixture.sparse([.fill(1, blocks)])
        let input = try handle(AndroidFixture.zip(images))
        defer { try? input.close() }
        let folder = root.appending(path: "bomb", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        await #expect {
            try await self.reader.unpack(input, into: folder, limit: 8 << 20)
        } throws: {
            if case ImageError.roomExceeded = $0 { true } else { false }
        }

        let files = AndroidFixture.whole.filter { $0.key != .boot }.map {
            ZIPFixture.File($0.key.fileName, $0.value)
        }
        var boot = ZIPFixture.File("boot.img", Data(count: 1 << 20))
        boot.size = AndroidImageReader.largestSmallImage + 1
        #expect(try await problem(ZIPFixture(files: files + [boot]).data()) == .tooLarge(.boot))
        // More, then less, than the size it says.
        for size: UInt64 in [4096, 2 << 20] {
            boot.size = size
            #expect(try await problem(ZIPFixture(files: files + [boot]).data()) == .archive(.malformed))
        }
    }

    // MARK: - The child

    var probe: URL {
        Bundle(for: AndroidImageReaderTests.self).bundleURL.deletingLastPathComponent()
            .appending(path: "OSMatesUnpackerProbe")
    }

    // The probe trusts AOSP's key alone, as osmatesd does.
    @Test func theChildAnswersInOneLine() async throws {
        let child = AndroidImageReader(executable: probe)
        for (zip, expected) in [
            (AndroidFixture.zip(AndroidFixture.whole), AndroidImageProblem.otherKey(.vbmeta)),
            (Data("no".utf8), .archive(.notAnArchive)),
        ] {
            let input = try handle(zip)
            defer { try? input.close() }
            #expect(try await child.read(input) == .unsuitable(expected))
            let folder = root.appending(path: "child", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            await #expect(throws: expected) { try await child.unpack(input, into: folder, limit: 1 << 30) }
            #expect(!FileManager.default.fileExists(atPath: folder.path))
        }
    }

    @Test func checksTheChildsLineAgain() async throws {
        var facts = Self.facts
        facts.build = "<b>"
        func line(_ reading: AndroidImageReading, _ partitions: Set<Partition> = Set(Partition.allCases)) throws
            -> String
        {
            let outcome = AndroidImageReader.Outcome.read(reading, partitions: partitions)
            return String(decoding: try JSONEncoder().encode(outcome), as: UTF8.self)
        }
        let bodies = [
            "echo '\(try line(.image(facts)))'", "echo '\(try line(.unsuitable(.otherProduct("a b"))))'",
            "echo '\(try line(.image(Self.facts), [.vbmeta]))'", "exit 0", "kill -TRAP $$",
        ]
        for (index, body) in bodies.enumerated() {
            let script = root.appending(path: "\(index).sh")
            try Data("#!/bin/sh\n\(body)\n".utf8).write(to: script)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
            let input = try handle(Data())
            defer { try? input.close() }
            await #expect(throws: ImageError.self, "\(index)") {
                try await AndroidImageReader(executable: script).read(input)
            }
        }
    }
}
