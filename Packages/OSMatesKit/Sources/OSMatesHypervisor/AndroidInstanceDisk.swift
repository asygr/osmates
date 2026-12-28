import CryptoKit
import Foundation
import OSMatesAndroidDisks
import OSMatesDomain

// The disk of an Android machine the host writes: the bootloader's environment and the boot configuration, signed, and
// Android's own factory reset protection, which stays.
extension AndroidDisks {
    // The guest writes it: copied by its place, and only its last byte is read.
    static let resetProtection = 3 << 20..<4 << 20

    static func writeInstance(
        configuration: AndroidBootConfiguration, signer: AndroidVerifiedBoot, resetProtection: Data = Data(),
        to url: URL
    ) throws {
        // The same settings give the same bytes, so a start that changes nothing writes nothing.
        func digest(_ name: String) -> Data {
            Data(SHA256.hash(data: Data("\(configuration.settings.serialNumber)/\(name)".utf8)))
        }
        let metadata = try signer.chain([
            .init(partition: "uboot_env", rollbackIndexLocation: 1),
            .init(partition: "bootconfig", rollbackIndexLocation: 2),
        ])
        let environment = try signer.partition(
            configuration.environment(), name: "uboot_env", salt: digest("uboot_env"))
        let bootconfig = try signer.partition(
            configuration.bootconfig(), name: "bootconfig", salt: digest("bootconfig"))
        try PartitionedImage(
            partitions: [
                .init(name: "uboot_env", content: .data(environment)),
                .init(name: "vbmeta", content: .data(metadata), minimumSize: metadataSize),
                .init(name: "frp", content: .data(resetProtection), minimumSize: 1 << 20),
                .init(name: "bootconfig", content: .data(bootconfig)),
            ],
            identifier: { name in
                let bytes = Array(digest("disk/\(name)").prefix(16))
                return bytes.withUnsafeBytes { UUID(uuid: $0.loadUnaligned(as: uuid_t.self)) }
            }
        ).write(to: url)
    }

    // What a cold start does with the disk, blank before the first: this machine's settings as they are now. Through
    // the storage the guest writes to, whose tracker marks what changes. Returns the OEM unlock switch, which Android's
    // OemLockService mirrors in that partition's last byte (PersistentDataBlockService).
    static func configureInstance(
        _ storage: any BlockStorage, configuration: AndroidBootConfiguration, signer: AndroidVerifiedBoot
    ) throws -> Bool {
        let failed = PartitionedImage.Failure.self
        guard storage.size == MachineBundle.androidInstanceSize else {
            throw failed.cannot("write \(storage.path)", "it has another size")
        }
        var old = Data(count: Int(MachineBundle.androidInstanceSize))
        guard old.withUnsafeMutableBytes({ storage.read(into: $0, at: 0) }) == .done else {
            throw failed.cannot("read \(storage.path)", "the read failed")
        }
        let file = FileManager.default.temporaryDirectory.appending(path: "android-\(UUID().uuidString).img")
        defer { try? FileManager.default.removeItem(at: file) }
        try writeInstance(
            configuration: configuration, signer: signer, resetProtection: old[resetProtection], to: file)
        let new = try Data(contentsOf: file)
        guard new.count == old.count else { throw failed.cannot("write \(storage.path)", "it has another size") }
        let block = 4096
        for start in stride(from: 0, to: new.count, by: block)
        where new[start..<start + block] != old[start..<start + block] {
            let written = new[start..<start + block].withUnsafeBytes { storage.write(from: $0, at: UInt64(start)) }
            guard written == .done else { throw failed.cannot("write \(storage.path)", "the write failed") }
        }
        guard case .done = storage.synchronize() else {
            throw failed.cannot("write \(storage.path)", "the sync failed")
        }
        return old[resetProtection.upperBound - 1] == 1
    }

    // The person's disk, blank before the first start: its partitions, which Android then formats.
    static func partitionData(_ storage: any BlockStorage) throws {
        let failed = PartitionedImage.Failure.self
        let edge = 1 << 20
        var first = Data(count: edge)
        guard first.withUnsafeMutableBytes({ storage.read(into: $0, at: 0) }) == .done else {
            throw failed.cannot("read \(storage.path)", "the read failed")
        }
        guard first.allSatisfy({ $0 == 0 }) else { return }
        let file = FileManager.default.temporaryDirectory.appending(path: "android-\(UUID().uuidString).img")
        defer { try? FileManager.default.removeItem(at: file) }
        try writeData(size: storage.size, to: file)
        let table = try FileHandle(forReadingFrom: file)
        defer { try? table.close() }
        // The backup first: a start that ends between the two begins again.
        for offset in [storage.size - UInt64(edge), 0] {
            try table.seek(toOffset: offset)
            let bytes = try table.read(upToCount: edge) ?? Data()
            guard bytes.withUnsafeBytes({ storage.write(from: $0, at: offset) }) == .done,
                case .done = storage.synchronize()
            else { throw failed.cannot("write \(storage.path)", "the write failed") }
        }
    }
}
