import CryptoKit
import Foundation
import OSMatesDomain
import Security

// One signed block of Android Verified Boot 2.0 (external/avb, libavb): its header, its signature and its descriptors,
// as untrusted input.
struct AndroidBootData {
    static let largest = 64 << 10
    static let mostDescriptors = 256
    // SHA-256 of external/avb/test/data/testkey_rsa4096's public key as avbtool writes it. Its private half is public.
    static let testKey = "7728e30f50bfa5cea165f473175a08803f6a8346642b5aa10913e9d9e6defef6"

    private static let headerSize = 256
    private static let footerSize = 64
    private static let sha256RSA4096: UInt32 = 2
    private static let modulusSize = 512

    struct Hash: Hashable {
        var size: UInt64
        var salt: Data
        var digest: Data

        func matches(_ image: Data) -> Bool {
            guard size <= UInt64(image.count) else { return false }
            var hash = SHA256()
            hash.update(data: salt)
            hash.update(data: image.prefix(Int(size)))
            return Data(hash.finalize()) == digest
        }
    }

    private(set) var chains: Set<String> = []
    private(set) var hashes: [String: Hash] = [:]
    private(set) var hashtrees: Set<String> = []
    private(set) var properties: [String: String] = [:]

    // The block at the start of a vbmeta image, or that the footer at the end of another image points to.
    init(
        of partition: AndroidImage.Partition, in image: Data, hasFooter: Bool, trusting key: String
    ) throws(AndroidImageProblem) {
        func fail(_ problem: (AndroidImage.Partition) -> AndroidImageProblem) -> AndroidImageProblem {
            problem(partition)
        }
        let damaged = fail(AndroidImageProblem.damagedBootData)
        var block = Data(image.prefix(Self.largest))
        if hasFooter {
            guard image.count >= Self.footerSize else { throw fail(AndroidImageProblem.unsigned) }
            let footer = Fields(image.suffix(Self.footerSize))
            guard footer.starts(with: "AVBf") else { throw fail(AndroidImageProblem.unsigned) }
            let (start, size) = (footer.read64(20), footer.read64(28))
            guard footer.read32(4) == 1, size <= UInt64(Self.largest), start <= UInt64(image.count - Self.footerSize),
                size <= UInt64(image.count - Self.footerSize) - start
            else { throw damaged }
            block = Data(image.dropFirst(Int(start)).prefix(Int(size)))
        }
        guard block.count >= Self.headerSize else { throw damaged }
        let header = Fields(block.prefix(Self.headerSize))
        guard header.starts(with: "AVB0"), header.read32(4) == 1 else { throw damaged }
        let room = UInt64(block.count - Self.headerSize)
        let (authentication, auxiliary) = (header.read64(12), header.read64(20))
        guard authentication % 64 == 0, auxiliary % 64 == 0, authentication <= room, auxiliary <= room - authentication
        else { throw damaged }
        let algorithm = header.read32(28)
        guard algorithm != 0 else { throw fail(AndroidImageProblem.unsigned) }
        let signedBody = Data(block.dropFirst(Self.headerSize + Int(authentication)).prefix(Int(auxiliary)))
        let proof = Data(block.dropFirst(Self.headerSize).prefix(Int(authentication)))
        guard let digest = header.slice(of: proof, at: 32), let signature = header.slice(of: proof, at: 48),
            let publicKey = header.slice(of: signedBody, at: 64), let descriptors = header.slice(of: signedBody, at: 96)
        else { throw damaged }
        guard algorithm == Self.sha256RSA4096, Data(SHA256.hash(data: publicKey)).hexText == key else {
            throw fail(AndroidImageProblem.otherKey)
        }
        let signed = block.prefix(Self.headerSize) + signedBody
        guard Data(SHA256.hash(data: signed)) == digest,
            Self.verifies(signature, of: signed, with: publicKey)
        else { throw fail(AndroidImageProblem.badSignature) }
        // Hashtree or whole verification disabled.
        guard header.read32(120) == 0 else { throw fail(AndroidImageProblem.verificationOff) }
        guard read(descriptors, key: publicKey) else { throw damaged }
    }

    // The key is its size, a precomputed word, the modulus and a precomputed number, all big-endian; the exponent is
    // always 65537 (avb_rsa.c).
    private static func verifies(_ signature: Data, of message: Data, with key: Data) -> Bool {
        guard key.count == 8 + 2 * modulusSize, signature.count == modulusSize,
            Fields(key).read32(0) == UInt32(modulusSize * 8)
        else { return false }
        let modulus = Data(key.dropFirst(8).prefix(modulusSize))
        // PKCS#1's RSAPublicKey in DER, for a modulus whose first bit is set.
        let integers = Data([0x02, 0x82, 0x02, 0x01, 0x00]) + modulus + Data([0x02, 0x03, 0x01, 0x00, 0x01])
        let der = Data([0x30, 0x82, UInt8(integers.count >> 8), UInt8(integers.count & 0xFF)]) + integers
        let attributes: [CFString: Any] = [
            kSecAttrKeyType: kSecAttrKeyTypeRSA, kSecAttrKeyClass: kSecAttrKeyClassPublic,
        ]
        guard let key = SecKeyCreateWithData(der as CFData, attributes as CFDictionary, nil) else { return false }
        return SecKeyVerifySignature(
            key, .rsaSignatureMessagePKCS1v15SHA256, message as CFData, signature as CFData, nil)
    }

    // MARK: - Descriptors

    // False for what libavb refuses, and for two descriptors that disagree.
    private mutating func read(_ descriptors: Data, key: Data) -> Bool {
        var rest = descriptors
        var count = 0
        while !rest.isEmpty {
            count += 1
            guard rest.count >= 16, count <= Self.mostDescriptors else { return false }
            let head = Fields(rest.prefix(16))
            let length = head.read64(8)
            guard length % 8 == 0, length <= UInt64(rest.count - 16) else { return false }
            let body = Data(rest.dropFirst(16).prefix(Int(length)))
            rest = Data(rest.dropFirst(16 + Int(length)))
            let isRead =
                switch head.read64(0) {
                case 0: readProperty(body)
                case 1: readHashtree(body)
                case 2: readHash(body)
                // A kernel command line, which the bootloader takes as signed.
                case 3: true
                case 4: readChain(body, key: key)
                default: false
                }
            guard isRead else { return false }
        }
        return true
    }

    private mutating func readProperty(_ body: Data) -> Bool {
        guard body.count >= 16 else { return false }
        let fields = Fields(body)
        let (keyLength, valueLength) = (fields.read64(0), fields.read64(8))
        // Each ends in a NUL.
        guard keyLength <= UInt64(Self.largest), valueLength <= UInt64(Self.largest),
            keyLength + valueLength + 2 <= UInt64(body.count - 16)
        else { return false }
        let name = String(decoding: body.dropFirst(16).prefix(Int(keyLength)), as: UTF8.self)
        let value = String(decoding: body.dropFirst(17 + Int(keyLength)).prefix(Int(valueLength)), as: UTF8.self)
        return Self.insert(value, for: name, into: &properties)
    }

    private mutating func readHashtree(_ body: Data) -> Bool {
        // AvbHashtreeDescriptor's fields to its root digest, whose name, salt and digest follow.
        guard let parts = Self.parts(body, lengthsAt: 88, dataAt: 164), parts[2].count >= 32 else { return false }
        let name = String(decoding: parts[0], as: UTF8.self)
        return AndroidImage.isPlain(name) && hashtrees.insert(name).inserted
    }

    private mutating func readHash(_ body: Data) -> Bool {
        guard let parts = Self.parts(body, lengthsAt: 40, dataAt: 116) else { return false }
        let fields = Fields(body)
        // SHA-256 is all the images use, in either slot.
        guard body.dropFirst(8).prefix(32) == Data("sha256".utf8) + Data(count: 26), fields.read32(52) == 0,
            parts[2].count == SHA256.byteCount
        else { return false }
        let hash = Hash(size: fields.read64(0), salt: parts[1], digest: parts[2])
        let name = String(decoding: parts[0], as: UTF8.self)
        return AndroidImage.isPlain(name) && Self.insert(hash, for: name, into: &hashes)
    }

    // The part named is signed with the same key.
    private mutating func readChain(_ body: Data, key: Data) -> Bool {
        guard body.count >= 76 else { return false }
        let fields = Fields(body)
        let (nameLength, keyLength) = (Int(fields.read32(4)), Int(fields.read32(8)))
        guard nameLength + keyLength <= body.count - 76, body.dropFirst(76 + nameLength).prefix(keyLength) == key else {
            return false
        }
        let name = String(decoding: body.dropFirst(76).prefix(nameLength), as: UTF8.self)
        return AndroidImage.isPlain(name) && chains.insert(name).inserted
    }

    // Three lengths side by side, and what they measure from `dataAt` on.
    private static func parts(_ body: Data, lengthsAt: Int, dataAt: Int) -> [Data]? {
        guard body.count >= dataAt else { return nil }
        let fields = Fields(body)
        var rest = body.dropFirst(dataAt)
        var parts: [Data] = []
        for index in 0..<3 {
            let length = Int(fields.read32(lengthsAt + 4 * index))
            guard length <= rest.count else { return nil }
            parts.append(Data(rest.prefix(length)))
            rest = rest.dropFirst(length)
        }
        return parts
    }

    private static func insert<Value: Equatable>(
        _ value: Value, for name: String, into values: inout [String: Value]
    ) -> Bool {
        guard values[name] == nil else { return values[name] == value }
        values[name] = value
        return true
    }

    // What another block of the same image adds; false when the two disagree.
    mutating func merge(_ other: AndroidBootData) -> Bool {
        guard hashtrees.isDisjoint(with: other.hashtrees), other.chains.isEmpty else { return false }
        hashtrees.formUnion(other.hashtrees)
        for (name, hash) in other.hashes where !Self.insert(hash, for: name, into: &hashes) { return false }
        for (name, value) in other.properties where !Self.insert(value, for: name, into: &properties) { return false }
        return true
    }
}

// Big-endian fields of a checked length.
private struct Fields {
    let bytes: [UInt8]

    init(_ data: Data) {
        bytes = [UInt8](data)
    }

    func starts(with magic: String) -> Bool { bytes.starts(with: magic.utf8) }

    func read32(_ offset: Int) -> UInt32 {
        bytes[offset..<offset + 4].reduce(0) { $0 << 8 | UInt32($1) }
    }

    func read64(_ offset: Int) -> UInt64 {
        bytes[offset..<offset + 8].reduce(0) { $0 << 8 | UInt64($1) }
    }

    // What an offset and a size here say of `block`.
    func slice(of block: Data, at offset: Int) -> Data? {
        let (start, size) = (read64(offset), read64(offset + 8))
        guard start <= UInt64(block.count), size <= UInt64(block.count) - start else { return nil }
        return Data(block.dropFirst(Int(start)).prefix(Int(size)))
    }
}
