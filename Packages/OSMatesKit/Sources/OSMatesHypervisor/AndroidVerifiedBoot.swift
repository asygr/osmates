import CryptoKit
import Foundation
import Security

// Android Verified Boot 2.0 metadata (external/avb, avb_vbmeta_image.h and avb_footer.h), for the two small partitions
// the host writes: the bootloader takes its environment and the boot configuration only signed.
struct AndroidVerifiedBoot {
    static let blockSize = 4096
    // What a partition leaves for its metadata, as avbtool does.
    static let metadataLimit = 69_632
    static let footerSize = 64
    private static let headerSize = 256
    // AVB_ALGORITHM_TYPE_SHA256_RSA4096.
    private static let algorithm: UInt32 = 2
    private static let signatureSize = 512
    private static let releaseSize = 48

    enum Failure: Error, Equatable {
        case badKey(String)
        case tooLarge
    }

    struct Chain {
        var partition: String
        var rollbackIndexLocation: UInt32
    }

    private let key: SecKey
    // The modulus with its precomputed values, as avbtool's extract_public_key writes it.
    private let publicKey: Data

    // `pem` is an RSA private key of 4096 bits in PKCS#1.
    init(pem: String, publicKey: Data) throws {
        let lines = pem.split(whereSeparator: \.isNewline).filter { !$0.hasPrefix("-----") }
        guard let der = Data(base64Encoded: lines.joined()) else { throw Failure.badKey("it is not PEM") }
        let attributes: [CFString: Any] = [
            kSecAttrKeyType: kSecAttrKeyTypeRSA, kSecAttrKeyClass: kSecAttrKeyClassPrivate,
        ]
        var error: Unmanaged<CFError>?
        guard let key = SecKeyCreateWithData(der as CFData, attributes as CFDictionary, &error) else {
            throw Failure.badKey(error.map { String(describing: $0.takeRetainedValue()) } ?? "it is no RSA key")
        }
        guard SecKeyGetBlockSize(key) == Self.signatureSize, publicKey.count == 8 + 2 * Self.signatureSize else {
            throw Failure.badKey("it is not of 4096 bits")
        }
        self.key = key
        self.publicKey = publicKey
    }

    // `image` at the start of a partition of whole blocks, then its signed metadata and the footer that finds it.
    func partition(_ image: Data, name: String, salt: Data) throws -> Data {
        let digest = Data(SHA256.hash(data: salt + image))
        let blob = try metadata(descriptors: Self.hashDescriptor(image.count, name: name, salt: salt, digest: digest))
        let start = Self.aligned(image.count, to: Self.blockSize)
        let size = Self.aligned(image.count + Self.metadataLimit, to: Self.blockSize)
        guard start + blob.count + Self.footerSize <= size else { throw Failure.tooLarge }
        var partition = Self.padded(image, to: start) + blob
        partition = Self.padded(partition, to: size - Self.footerSize)
        partition += Data("AVBf".utf8) + Self.big(UInt32(1)) + Self.big(UInt32(0)) + Self.big(UInt64(image.count))
        partition += Self.big(UInt64(start)) + Self.big(UInt64(blob.count)) + Data(count: 28)
        return partition
    }

    // The metadata partition that trusts the partitions named, signed with this same key.
    func chain(_ chains: [Chain]) throws -> Data {
        let descriptors = chains.reduce(into: Data()) { $0 += Self.chainDescriptor($1, publicKey: publicKey) }
        return try metadata(descriptors: descriptors)
    }

    private func metadata(descriptors: Data) throws -> Data {
        let auxiliary = Self.padded(
            descriptors + publicKey, to: Self.aligned(descriptors.count + publicKey.count, to: 64))
        let hashSize = SHA256.byteCount
        let authenticationSize = Self.aligned(hashSize + Self.signatureSize, to: 64)
        var header = Data("AVB0".utf8) + Self.big(UInt32(1)) + Self.big(UInt32(0))
        header += Self.big(UInt64(authenticationSize)) + Self.big(UInt64(auxiliary.count)) + Self.big(Self.algorithm)
        header += Self.big(UInt64(0)) + Self.big(UInt64(hashSize))
        header += Self.big(UInt64(hashSize)) + Self.big(UInt64(Self.signatureSize))
        header += Self.big(UInt64(descriptors.count)) + Self.big(UInt64(publicKey.count))
        // No metadata of the key's; then where the descriptors are.
        header += Self.big(UInt64(descriptors.count + publicKey.count)) + Self.big(UInt64(0))
        header += Self.big(UInt64(0)) + Self.big(UInt64(descriptors.count))
        // The rollback index, the flags and the index's place, all 0.
        header += Data(count: 16)
        header += Self.padded(Data("OSMates".utf8), to: Self.releaseSize)
        header = Self.padded(header, to: Self.headerSize)
        let signed = header + auxiliary
        var error: Unmanaged<CFError>?
        guard
            let signature = SecKeyCreateSignature(
                key, .rsaSignatureMessagePKCS1v15SHA256, signed as CFData, &error) as Data?
        else {
            throw Failure.badKey(error.map { String(describing: $0.takeRetainedValue()) } ?? "it does not sign")
        }
        let authentication = Data(SHA256.hash(data: signed)) + signature
        return header + Self.padded(authentication, to: authenticationSize) + auxiliary
    }

    // AvbHashDescriptor.
    private static func hashDescriptor(_ size: Int, name: String, salt: Data, digest: Data) -> Data {
        var body = big(UInt64(size)) + padded(Data("sha256".utf8), to: 32) + big(UInt32(name.utf8.count))
        body += big(UInt32(salt.count)) + big(UInt32(digest.count)) + big(UInt32(0)) + Data(count: 60)
        return descriptor(tag: 2, body + Data(name.utf8) + salt + digest)
    }

    // AvbChainPartitionDescriptor.
    private static func chainDescriptor(_ chain: Chain, publicKey: Data) -> Data {
        var body = big(chain.rollbackIndexLocation) + big(UInt32(chain.partition.utf8.count))
        body += big(UInt32(publicKey.count)) + big(UInt32(0)) + Data(count: 60)
        return descriptor(tag: 4, body + Data(chain.partition.utf8) + publicKey)
    }

    private static func descriptor(tag: UInt64, _ body: Data) -> Data {
        let size = aligned(body.count, to: 8)
        return big(tag) + big(UInt64(size)) + padded(body, to: size)
    }

    private static func aligned(_ value: Int, to unit: Int) -> Int {
        (value + unit - 1) / unit * unit
    }

    private static func padded(_ data: Data, to size: Int) -> Data {
        data + Data(count: max(0, size - data.count))
    }

    private static func big<Value: FixedWidthInteger>(_ value: Value) -> Data {
        withUnsafeBytes(of: value.bigEndian) { Data($0) }
    }
}
