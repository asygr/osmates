import Foundation
import OSMatesTesting

@testable import OSMatesDomain
@testable import OSMatesImages

// A zip's records, patched around content the directory still describes, plain or ZIP64: what an entry gives is as
// long as it says.
enum ZIPFuzz {
    struct Built {
        var bytes: [UInt8]
        var regions: [Range<Int>]
    }

    static let built: [Built] = [false, true].map { isZIP64 in
        var described = ZIPFixture.File("vbmeta.img", Data(count: 4096))
        described.flags = 8
        let files = [ZIPFixture.File("a.txt", Data("some text".utf8), deflated: false), described]
        let bytes = [UInt8](ZIPFixture(files: files, isZIP64: isZIP64).data())
        guard let directory = Data(bytes).range(of: Data([0x50, 0x4B, 1, 2]))?.lowerBound else {
            fatalError("zip: no directory in the fixture")
        }
        return Built(bytes: bytes, regions: [0..<48, 0..<directory, directory..<bytes.count])
    }

    static let target = FuzzTarget(
        name: "zip", maximumSize: 1024,
        words: [0, 1, 8, 22, 30, 46, 56, 0xFFFF, 0xFFFF_FFFF, UInt64.max],
        tokens: [
            [0x50, 0x4B, 1, 2], [0x50, 0x4B, 3, 4], [0x50, 0x4B, 5, 6], [0x50, 0x4B, 6, 6], [0x50, 0x4B, 6, 7],
        ],
        seeds: seeds
    ) { bytes in
        var input = FuzzInput(bytes)
        let made = built[input.choice(built.count)]
        var zip = made.bytes
        input.patch(&zip, regions: made.regions)
        FuzzFiles.reading(zip) { input in
            guard let zip = try? ZIPReader(input) else { return }
            for entry in zip.entries.values where entry.size <= 1 << 20 {
                guard let source = try? zip.source(of: entry) else { continue }
                do {
                    while try source.read(upTo: 1 << 16) != nil {}
                } catch {
                    continue
                }
                guard source.delivered == entry.size else { fatalError("zip: an entry of another size") }
            }
        }
    }

    static var seeds: [FuzzSeed] {
        built.indices.map { index in
            var program = FuzzProgram()
            program.choice(index, of: built.count)
            return FuzzSeed(index == 0 ? "plain" : "zip64", program.bytes)
        }
    }
}

// An Android image's signed parts, patched and then signed again so that the descriptors are read, alone and in a whole
// zip, and its sparse images: nothing is written past the size the header gives.
enum AndroidImageFuzz {
    static let descriptors: [UInt8] = [UInt8](
        Data(
            [
                AndroidDescriptor.property("com.android.build.vendor.os_version", "17"),
                AndroidDescriptor.hash("pvmfw", of: Data([1, 2, 3])), AndroidDescriptor.hashtree("system"),
                AndroidDescriptor.chain("boot", key: AndroidFixture.trusted.publicKey),
            ].joined()))
    static let boot = [UInt8](AndroidFixture().footed(.boot))
    static let sparse = [UInt8](
        AndroidFixture.sparse([.raw(Data(repeating: 1, count: 4096)), .fill(7, 2), .skip(3), .raw(Data(count: 4096))]))
    static let largest: UInt64 = 1 << 20
    // A build with every partition and one from before pvmfw, with the root's descriptors.
    static let builds: [(images: [AndroidImage.Partition: Data], root: [UInt8])] = [
        AndroidFixture.whole, AndroidFixture.withoutFirmware,
    ].map { images in
        guard let root = images[.vbmeta] else { fatalError("android-image: no root in the fixture") }
        // The descriptors' size, from the header, and their place behind it and the signature.
        let size = root[104..<112].reduce(0) { $0 << 8 | Int($1) }
        return (images, [UInt8](root[832..<832 + size]))
    }

    static func readBuild(_ input: inout FuzzInput) {
        let build = builds[input.choice(builds.count)]
        var root = build.root
        input.patch(&root, regions: [0..<root.count])
        var images = build.images
        images[.vbmeta] = AndroidFixture.trusted.metadata(Data(root))
        FuzzFiles.reading([UInt8](AndroidFixture.zip(images, deflated: false))) { zip in
            guard
                let read = try? AndroidImageReader.image(zip, output: nil, trusting: AndroidFixture.trusted.digest)
            else { return }
            guard read.partitions == Set(images.keys), let signed = images[.vbmeta],
                let data = try? AndroidBootData(
                    of: .vbmeta, in: signed, hasFooter: false, trusting: AndroidFixture.trusted.digest)
            else { fatalError("android-image: another set of partitions than the zip's") }
            let named = data.chains.union(data.hashes.keys)
            guard named.isSubset(of: read.partitions.map(\.rawValue)),
                read.partitions.contains(.pvmfw) == named.contains("pvmfw")
            else { fatalError("android-image: other partitions than its boot data names") }
        }
    }

    static let target: FuzzTarget = {
        var target = FuzzTarget(
            name: "android-image", maximumSize: 2048,
            words: [0, 1, 2, 4, 8, 12, 28, 32, 64, 256, 4096, 65_536, UInt64(UInt32.max), UInt64.max],
            tokens: ["AVB0", "AVBf", "sha256", "boot", "pvmfw"].map { Array($0.utf8) } + [
                [0xC1, 0xCA], [0xC2, 0xCA], [0xC3, 0xCA],
            ],
            seeds: seeds
        ) { bytes in
            var input = FuzzInput(bytes)
            let key = AndroidFixture.trusted
            switch input.choice(4) {
            case 0:
                var descriptors = descriptors
                input.patch(&descriptors, regions: [0..<descriptors.count])
                let image = key.metadata(Data(descriptors))
                _ = try? AndroidBootData(of: .vbmeta, in: image, hasFooter: false, trusting: key.digest)
            case 1:
                var image = boot
                let start = AndroidFixture().content(.boot).count
                input.patch(&image, regions: [start..<start + 256, image.count - 64..<image.count])
                _ = try? AndroidBootData(of: .boot, in: Data(image), hasFooter: true, trusting: key.digest)
            case 2:
                var image = sparse
                input.patch(&image, regions: [0..<28, 0..<image.count])
                var rest = Data(image)[...]
                let source = ByteSource { count in
                    defer { rest = rest.dropFirst(count) }
                    return rest.isEmpty ? nil : Data(rest.prefix(count))
                }
                guard let reader = try? AndroidSparseReader(source, largest: largest) else { return }
                guard reader.size <= largest else { fatalError("android-image: a sparse image past its bound") }
                try? reader.expand { data, offset in
                    guard offset + UInt64(data.count) <= reader.size else {
                        fatalError("android-image: a write past the sparse image")
                    }
                }
            default:
                readBuild(&input)
            }
        }
        target.prepare = { _ = (AndroidFixture.trusted, boot, builds) }
        return target
    }()

    static var seeds: [FuzzSeed] {
        ["descriptors", "footer", "sparse"].enumerated().map { index, label in
            var program = FuzzProgram()
            program.choice(index, of: 4)
            return FuzzSeed(label, program.bytes)
        }
            + ["build", "build-without-pvmfw"].enumerated().map { index, label in
                var program = FuzzProgram()
                program.choice(3, of: 4)
                program.choice(index, of: builds.count)
                return FuzzSeed(label, program.bytes)
            }
    }
}
