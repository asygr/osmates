import CryptoKit
import Foundation
import OSMatesDomain
import Security
import Synchronization

@testable import OSMatesImages

// A small Android image zip made here, signed with a key of this process, whose every part a test can change before or
// after it is signed.
struct AndroidFixture {
    var version = "17"
    var build = "17174557"
    var product = AndroidImage.product
    var type = "userdebug"
    var securityPatch = "2026-12-05"
    var kernelFlags: UInt64 = 0b1010
    var flags: [AndroidImage.Partition: UInt32] = [:]
    var signers: [AndroidImage.Partition: AndroidSigner] = [:]
    var chained = ["boot", "init_boot", "vbmeta_system", "vbmeta_system_dlkm", "vbmeta_vendor_dlkm"]
    var hashed: [AndroidImage.Partition] = [.pvmfw, .vendorBoot]
    var hashtrees = AndroidImageReader.hashtrees
    var extraProperties: [(String, String)] = []
    // More of vbmeta_system's descriptors.
    var systemDescriptors: [Data] = []

    static let publishedZip = ProcessInfo.processInfo.environment["OSMATES_ANDROID_IMAGE_ZIP"]

    // The images of an unchanged fixture, made and signed once.
    static let whole = AndroidFixture().images()
    // A build from before the partition: neither the zip nor its boot data has it.
    static let withoutFirmware = AndroidFixture(build: "17000000", hashed: [.vendorBoot]).images().filter {
        $0.key != .pvmfw
    }
    static let trusted = AndroidSigner()
    // The same key laid out with another precomputed number, which makes it another to the reader.
    static let other = trusted.laidOutAnew()
    // An RSA key takes seconds to make: suites wait for it here, off the threads every other test runs on.
    static let ready = Task {
        await withCheckedContinuation { made in
            DispatchQueue.global().async {
                _ = whole
                made.resume()
            }
        }
    }

    func fingerprint(product: String? = nil) -> String {
        "generic/\(product ?? self.product)/vsoc_arm64_only:\(version)/CP4A.261205.010/\(build):\(type)/test-keys"
    }

    func signer(_ partition: AndroidImage.Partition) -> AndroidSigner { signers[partition] ?? Self.trusted }

    static func filler(_ count: Int, _ seed: UInt8) -> Data {
        Data((0..<count).map { UInt8(truncatingIfNeeded: ($0 &* 31) ^ ($0 >> 7)) ^ seed })
    }

    // What the hashes cover, before any footer.
    func content(_ partition: AndroidImage.Partition) -> Data {
        guard partition == .boot else { return Self.filler(12_288, UInt8(partition.rawValue.utf8.count)) }
        var kernel = Self.filler(8192, 9)
        kernel.replaceSubrange(24..<32, with: withUnsafeBytes(of: kernelFlags.littleEndian) { Data($0) })
        kernel.replaceSubrange(56..<60, with: Data("ARM\u{64}".utf8))
        return Data("ANDROID!".utf8) + Data(count: 4088) + kernel
    }

    // An image in a partition of 64 KiB with its own signed data and the footer that finds it.
    func footed(_ partition: AndroidImage.Partition) -> Data {
        let content = content(partition)
        let blob = signer(partition).metadata(
            [
                AndroidDescriptor.hash(partition.rawValue, of: content),
                AndroidDescriptor.property("com.android.build.\(partition.rawValue).os_version", version),
                AndroidDescriptor.property("com.android.build.\(partition.rawValue).fingerprint", fingerprint()),
            ], flags: flags[partition] ?? 0)
        var image = content + blob
        image += Data(count: 65_536 - 64 - image.count)
        image += Data("AVBf".utf8) + big(UInt32(1)) + big(UInt32(0)) + big(UInt64(content.count))
        return image + big(UInt64(content.count)) + big(UInt64(blob.count)) + Data(count: 28)
    }

    func images() -> [AndroidImage.Partition: Data] {
        var images: [AndroidImage.Partition: Data] = [:]
        images[.boot] = footed(.boot)
        images[.initBoot] = footed(.initBoot)
        images[.vendorBoot] = content(.vendorBoot) + Data(count: 4096)
        images[.pvmfw] = content(.pvmfw) + Data(count: 4096)
        images[.super] = Self.sparse([
            .raw(Self.filler(8192, 3)), .skip(4), .fill(0x0102_0304, 2), .raw(Data(count: 4096)),
        ])
        let trees = Set(hashtrees)
        func tree(_ names: [String]) -> [Data] { names.filter(trees.contains).map(AndroidDescriptor.hashtree) }
        let root =
            chained.map { AndroidDescriptor.chain($0, key: signer(.vbmeta).publicKey) }
            + [
                AndroidDescriptor.property("com.android.build.vendor.os_version", version),
                AndroidDescriptor.property("com.android.build.vendor.fingerprint", fingerprint()),
            ] + extraProperties.map { AndroidDescriptor.property($0.0, $0.1) }
            + hashed.map { AndroidDescriptor.hash($0.rawValue, of: content($0)) } + tree(["odm", "odm_dlkm", "vendor"])
        let system =
            [
                AndroidDescriptor.property("com.android.build.system.os_version", version),
                AndroidDescriptor.property(
                    "com.android.build.system.fingerprint", fingerprint(product: "generic_system")),
                AndroidDescriptor.property("com.android.build.system.security_patch", securityPatch),
            ] + tree(["product", "system", "system_ext"]) + systemDescriptors
        for (partition, descriptors) in [
            (AndroidImage.Partition.vbmeta, root), (.vbmetaSystem, system), (.vbmetaSystemDLKM, tree(["system_dlkm"])),
            (.vbmetaVendorDLKM, tree(["vendor_dlkm"])),
        ] {
            images[partition] = signer(partition).metadata(descriptors, flags: flags[partition] ?? 0)
        }
        return images
    }

    static func zip(_ images: [AndroidImage.Partition: Data], deflated: Bool = true) -> Data {
        ZIPFixture(
            files: [ZIPFixture.File("android-info.txt", Data("config=phone\n".utf8))]
                + AndroidImage.Partition.allCases.compactMap { partition in
                    images[partition].map { ZIPFixture.File(partition.fileName, $0, deflated: deflated) }
                }
        ).data()
    }

    func zip() -> Data { Self.zip(images()) }

    // MARK: - Sparse images

    enum Chunk {
        case raw(Data)
        case fill(UInt32, UInt32)
        case skip(UInt32)
        // A kind, a count of blocks, and what follows the header.
        case other(UInt16, UInt32, Data)
    }

    static func sparse(_ chunks: [Chunk], blocks: UInt32? = nil) -> Data {
        var body = Data()
        var total: UInt32 = 0
        for chunk in chunks {
            let (kind, count, data): (UInt16, UInt32, Data) =
                switch chunk {
                case .raw(let data): (0xCAC1, UInt32(data.count / 4096), data)
                case .fill(let word, let count): (0xCAC2, count, little(word))
                case .skip(let count): (0xCAC3, count, Data())
                case .other(let kind, let count, let data): (kind, count, data)
                }
            body += little(kind) + little(UInt16(0)) + little(count) + little(UInt32(12 + data.count)) + data
            total += count
        }
        var header = little(UInt32(0xED26_FF3A)) + little(UInt16(1)) + little(UInt16(0)) + little(UInt16(28))
        header += little(UInt16(12)) + little(UInt32(4096)) + little(blocks ?? total)
        return header + little(UInt32(chunks.count)) + little(UInt32(0)) + body
    }
}

// An RSA key of 4096 bits, in memory only, and AVB metadata signed with it as avbtool lays it out.
struct AndroidSigner: @unchecked Sendable {
    private let key: SecKey
    let publicKey: Data

    private init(key: SecKey, publicKey: Data) {
        self.key = key
        self.publicKey = publicKey
    }

    func laidOutAnew() -> AndroidSigner {
        AndroidSigner(key: key, publicKey: publicKey.dropLast() + Data([1]))
    }

    var digest: String { Data(SHA256.hash(data: publicKey)).hexText }

    init() {
        let attributes: [CFString: Any] = [kSecAttrKeyType: kSecAttrKeyTypeRSA, kSecAttrKeySizeInBits: 4096]
        guard let key = SecKeyCreateRandomKey(attributes as CFDictionary, nil),
            let der = SecKeyCopyPublicKey(key).flatMap({ SecKeyCopyExternalRepresentation($0, nil) }) as Data?
        else { fatalError("no RSA key") }
        self.key = key
        // The sequence's and the integer's headers and the modulus' leading zero take nine bytes.
        publicKey = big(UInt32(4096)) + Data(count: 4) + Data(der.dropFirst(9).prefix(512)) + Data(count: 512)
    }

    func metadata(_ descriptors: [Data], flags: UInt32 = 0, algorithm: UInt32 = 2) -> Data {
        metadata(Data(descriptors.joined()), flags: flags, algorithm: algorithm)
    }

    func metadata(_ descriptors: Data, flags: UInt32 = 0, algorithm: UInt32 = 2) -> Data {
        func padded(_ data: Data) -> Data { data + Data(count: (64 - data.count % 64) % 64) }
        let auxiliary = padded(descriptors + publicKey)
        var header = Data("AVB0".utf8) + big(UInt32(1)) + big(UInt32(0)) + big(UInt64(576))
        header += big(UInt64(auxiliary.count)) + big(algorithm)
        for number in [0, 32, 32, 512, descriptors.count, publicKey.count, 0, 0, 0, descriptors.count, 0] {
            header += big(UInt64(number))
        }
        header += big(flags) + Data(count: 4) + Data("fixture".utf8)
        header += Data(count: 256 - header.count)
        let signed = header + auxiliary
        let digest = Data(SHA256.hash(data: signed))
        return header + padded(digest + signature(of: signed, digest: digest)) + auxiliary
    }

    // Security signs one message at a time, and a test that waits for its turn holds a thread the others need. What is
    // signed holds the public key, and the same message has the same signature.
    private static let signatures = Mutex<[Data: Data]>([:])

    private func signature(of message: Data, digest: Data) -> Data {
        if let made = Self.signatures.withLock({ $0[digest] }) { return made }
        guard
            let signature = SecKeyCreateSignature(
                key, .rsaSignatureMessagePKCS1v15SHA256, message as CFData, nil) as Data?
        else { fatalError("the key does not sign") }
        Self.signatures.withLock { $0[digest] = signature }
        return signature
    }
}

enum AndroidDescriptor {
    static let salt = Data(repeating: 0x5A, count: 32)

    static func hash(_ name: String, of content: Data, size: UInt64? = nil) -> Data {
        var body = big(size ?? UInt64(content.count)) + algorithm + lengths(name)
        body += big(UInt32(0)) + Data(count: 60) + Data(name.utf8) + salt
        return descriptor(2, body + Data(SHA256.hash(data: salt + content)))
    }

    static func hashtree(_ name: String) -> Data {
        descriptor(
            1, Data(count: 56) + algorithm + lengths(name) + Data(count: 64) + Data(name.utf8) + salt + salt)
    }

    static func property(_ name: String, _ value: String) -> Data {
        descriptor(
            0, big(UInt64(name.utf8.count)) + big(UInt64(value.utf8.count)) + Data("\(name)\u{0}\(value)\u{0}".utf8))
    }

    static func chain(_ name: String, key: Data) -> Data {
        descriptor(
            4,
            big(UInt32(1)) + big(UInt32(name.utf8.count)) + big(UInt32(key.count)) + Data(count: 64)
                + Data(name.utf8) + key)
    }

    static func descriptor(_ tag: UInt64, _ body: Data) -> Data {
        let body = body + Data(count: (8 - body.count % 8) % 8)
        return big(tag) + big(UInt64(body.count)) + body
    }

    private static let algorithm = Data("sha256".utf8) + Data(count: 26)

    private static func lengths(_ name: String) -> Data {
        big(UInt32(name.utf8.count)) + big(UInt32(32)) + big(UInt32(32))
    }
}

func big<Value: FixedWidthInteger>(_ value: Value) -> Data { withUnsafeBytes(of: value.bigEndian) { Data($0) } }
func little<Value: FixedWidthInteger>(_ value: Value) -> Data { withUnsafeBytes(of: value.littleEndian) { Data($0) } }

// A ZIP archive whose records a test can make lie.
struct ZIPFixture {
    struct File {
        var name: String
        var stored: Data
        var method: UInt16
        var size: UInt64
        var checksum: UInt32
        var flags: UInt16 = 0
        // In the directory alone.
        var directoryName: String?
        var offset: UInt64?

        init(_ name: String, _ content: Data, deflated: Bool = true) {
            self.name = name
            method = deflated ? 8 : 0
            size = UInt64(content.count)
            checksum = CRC32.checksum([UInt8](content))
            // Compression's zlib algorithm writes raw deflate, as a zip holds it.
            stored = deflated ? (try? (content as NSData).compressed(using: .zlib) as Data) ?? Data() : content
        }
    }

    var files: [File]
    var isZIP64 = false
    var comment = Data()

    func data() -> Data {
        var archive = Data()
        var directory = Data()
        for file in files {
            let offset = file.offset ?? UInt64(archive.count)
            let hasDescriptor = file.flags & 8 != 0
            let sizes = little(UInt32(file.stored.count)) + little(UInt32(truncatingIfNeeded: file.size))
            let common = little(file.flags) + little(file.method) + Data(count: 4)
            archive += little(UInt32(0x0403_4B50)) + little(UInt16(20)) + common
            archive += hasDescriptor ? Data(count: 12) : little(file.checksum) + sizes
            archive += little(UInt16(file.name.utf8.count)) + little(UInt16(0)) + Data(file.name.utf8) + file.stored
            if hasDescriptor {
                archive += little(UInt32(0x0807_4B50)) + little(file.checksum) + sizes
            }
            let name = Data((file.directoryName ?? file.name).utf8)
            var extra = Data()
            if isZIP64 {
                extra = little(UInt16(1)) + little(UInt16(24)) + little(file.size)
                extra += little(UInt64(file.stored.count)) + little(offset)
            }
            directory += little(UInt32(0x0201_4B50)) + little(UInt16(20)) + little(UInt16(20)) + common
            directory += little(file.checksum) + (isZIP64 ? Data(repeating: 0xFF, count: 8) : sizes)
            directory += little(UInt16(name.count)) + little(UInt16(extra.count)) + Data(count: 10)
            directory += (isZIP64 ? Data(repeating: 0xFF, count: 4) : little(UInt32(offset))) + name + extra
        }
        let start = UInt64(archive.count)
        archive += directory
        if isZIP64 {
            let count = little(UInt64(files.count))
            archive += little(UInt32(0x0606_4B50)) + little(UInt64(44)) + little(UInt16(45)) + little(UInt16(45))
            archive += Data(count: 8) + count + count + little(UInt64(directory.count)) + little(start)
            archive += little(UInt32(0x0706_4B50)) + Data(count: 4) + little(start + UInt64(directory.count))
            archive += little(UInt32(1))
        }
        let count = isZIP64 ? UInt16.max : UInt16(files.count)
        archive += little(UInt32(0x0605_4B50)) + Data(count: 4) + little(count) + little(count)
        archive += isZIP64 ? Data(repeating: 0xFF, count: 8) : little(UInt32(directory.count)) + little(UInt32(start))
        return archive + little(UInt16(comment.count)) + comment
    }
}
