import CryptoKit
import Foundation
import OSMatesAndroidDisks
import OSMatesDomain
import OSMatesTesting
import Security
import Testing

@testable import OSMatesHypervisor

@Suite(.timeLimit(.minutes(1))) final class AndroidDisksTests {
    let folder = FileManager.default.temporaryDirectory.appending(
        path: "AndroidDisksTests-\(UUID().uuidString)", directoryHint: .isDirectory)

    init() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    deinit {
        try? FileManager.default.removeItem(at: folder)
    }

    struct SigningKey: Sendable {
        var pem: String
        var publicKey: Data
        var modulus: Data

        var verifying: SecKey? {
            let attributes: [CFString: Any] = [
                kSecAttrKeyType: kSecAttrKeyTypeRSA, kSecAttrKeyClass: kSecAttrKeyClassPublic,
            ]
            return SecKeyCreateWithData(modulus as CFData, attributes as CFDictionary, nil)
        }
    }

    // As avbtool lays the public key out; the test does not check its precomputed values.
    static let key: SigningKey? = {
        let attributes: [CFString: Any] = [kSecAttrKeyType: kSecAttrKeyTypeRSA, kSecAttrKeySizeInBits: 4096]
        guard let key = SecKeyCreateRandomKey(attributes as CFDictionary, nil),
            let verifying = SecKeyCopyPublicKey(key),
            let der = SecKeyCopyExternalRepresentation(key, nil) as Data?,
            let modulus = SecKeyCopyExternalRepresentation(verifying, nil) as Data?
        else { return nil }
        let pem = "-----BEGIN RSA PRIVATE KEY-----\n\(der.base64EncodedString())\n-----END RSA PRIVATE KEY-----\n"
        return SigningKey(
            pem: pem, publicKey: Data([0, 0, 0x10, 0]) + Data((0..<1028).map { UInt8(truncatingIfNeeded: $0) }),
            modulus: modulus)
    }()

    static func sparse(_ chunks: [(type: UInt16, blocks: UInt32, data: [UInt8])], blocks: UInt32) -> Data {
        var image = AML.bytes(UInt32(0xED26_FF3A)) + AML.bytes(UInt16(1)) + AML.bytes(UInt16(0))
        image += AML.bytes(UInt16(28)) + AML.bytes(UInt16(12)) + AML.bytes(UInt32(4096)) + AML.bytes(blocks)
        image += AML.bytes(UInt32(chunks.count)) + AML.bytes(UInt32(0))
        for chunk in chunks {
            image += AML.bytes(chunk.type) + AML.bytes(UInt16(0)) + AML.bytes(chunk.blocks)
            image += AML.bytes(UInt32(12 + chunk.data.count)) + chunk.data
        }
        return Data(image)
    }

    func table(of url: URL) throws -> (GUIDPartitionTable, Data) {
        let disk = try Data(contentsOf: url)
        let size = UInt64(disk.count)
        let location = try GUIDPartitionTable.locate(head: disk.prefix(8192), diskSize: size)
        let entries = disk[Int(location.entries.lowerBound)..<Int(location.entries.upperBound)]
        return (
            try GUIDPartitionTable.parse(head: disk.prefix(8192), entries: Data(entries), diskSize: size), disk
        )
    }

    func name(_ partition: GUIDPartitionTable.Partition, in table: GUIDPartitionTable) -> String {
        let entry = [UInt8](table.entries)[(partition.index * 128 + 56)..<(partition.index * 128 + 128)]
        let units = stride(from: entry.startIndex, to: entry.endIndex, by: 2).map {
            UInt16(entry[$0]) | UInt16(entry[$0 + 1]) << 8
        }
        return String(decoding: units.prefix { $0 != 0 }, as: UTF16.self)
    }

    @Test func writesAPartitionedDisk() throws {
        let raw = folder.appending(path: "raw.img")
        try Data(repeating: 7, count: 5000).write(to: raw)
        let sparse = folder.appending(path: "sparse.img")
        let block = [UInt8](repeating: 3, count: 4096)
        try Self.sparse([(0xCAC1, 1, block), (0xCAC3, 600, []), (0xCAC2, 2, [1, 2, 3, 4])], blocks: 603).write(
            to: sparse)
        let disk = folder.appending(path: "disk.img")
        try PartitionedImage(partitions: [
            .init(name: "first", content: .file(raw)), .init(name: "blank", content: .blank, minimumSize: 64 << 20),
            .init(name: "sparse", content: .file(sparse)), .init(name: "last", content: .data(Data([9]))),
        ]).write(to: disk)
        let (table, bytes) = try table(of: disk)
        #expect(table.partitions.map { name($0, in: table) } == ["first", "blank", "sparse", "last"])
        #expect(table.partitions.allSatisfy { $0.type == PartitionedImage.type && $0.first % 2048 == 0 })
        #expect(table.partitions.map(\.blocks) == [16, 64 << 11, 603 * 8, 8])
        let starts = table.partitions.map { Int($0.first) * 512 }
        #expect(bytes[starts[0]..<starts[0] + 5000].allSatisfy { $0 == 7 } && bytes[starts[0] + 5000] == 0)
        #expect(Array(bytes[starts[2]..<starts[2] + 4096]) == block)
        #expect(bytes[(starts[2] + 4096)..<(starts[2] + 601 * 4096)].allSatisfy { $0 == 0 })
        #expect(Array(bytes[(starts[2] + 601 * 4096)...].prefix(6)) == [1, 2, 3, 4, 1, 2])
        #expect(bytes[starts[3]] == 9)
        let values = try disk.resourceValues(forKeys: [.fileAllocatedSizeKey])
        // APFS fills a gap under about 16 MiB.
        #expect((values.fileAllocatedSize ?? .max) < 32 << 20, "the holes stay holes")
        // The backup header is the last sector, and names the array before it.
        let backup = Array(bytes.suffix(512))
        #expect(Array(backup.prefix(8)) == Array("EFI PART".utf8))
        #expect(Data(bytes.suffix(33 * 512).prefix(32 * 512)) == table.entries)
    }

    @Test func keepsThePersonsDataOnADiskOfItsOwn() throws {
        let partitions = AndroidImage.Partition.allCases
        for (index, partition) in partitions.enumerated() {
            try Data(repeating: UInt8(index + 1), count: 4096).write(to: folder.appending(path: partition.fileName))
        }
        let key = try #require(Self.key)
        let configuration = AndroidBootConfiguration(
            settings: .init(serialNumber: "ONE", memorySize: 4 << 30, density: 320))
        let disks = ["system", "instance", "data"].map { folder.appending(path: "\($0).disk") }
        try AndroidDisks.writeSystem(Set(partitions), images: folder, to: disks[0])
        try AndroidDisks.writeInstance(
            configuration: configuration, signer: AndroidVerifiedBoot(pem: key.pem, publicKey: key.publicKey),
            to: disks[1])
        try AndroidDisks.writeData(size: 96 << 20, to: disks[2])
        let tables = try disks.map { try table(of: $0) }
        let names = tables.map { table, _ in table.partitions.map { name($0, in: table) } }
        #expect(
            names[0] == [
                "boot_a", "boot_b", "init_boot_a", "init_boot_b", "misc", "pvmfw_a", "pvmfw_b", "super", "vbmeta_a",
                "vbmeta_b", "vbmeta_system_a", "vbmeta_system_b", "vbmeta_system_dlkm_a", "vbmeta_system_dlkm_b",
                "vbmeta_vendor_dlkm_a", "vbmeta_vendor_dlkm_b", "vendor_boot_a", "vendor_boot_b",
            ])
        #expect(names[1] == ["uboot_env", "vbmeta", "frp", "bootconfig"])
        #expect(names[2] == ["metadata", "userdata"])
        #expect(tables[2].0.partitions.map(\.blocks) == [64 << 11, 30 << 11])
        #expect(tables[2].1.count == 96 << 20 && tables[1].1.count == Int(MachineBundle.androidInstanceSize))
        let allocated = try disks[2].resourceValues(forKeys: [.fileAllocatedSizeKey]).fileAllocatedSize
        #expect((allocated ?? .max) < 32 << 20, "Android formats what is blank")
    }

    // A blank disk before the first start, then a clone's or a changed machine's: Android's own partition stays.
    @Test func writesTheMachinesSettingsAtAStart() throws {
        let disk = folder.appending(path: "instance.img")
        try Data(count: Int(MachineBundle.androidInstanceSize)).write(to: disk)
        let signer = try AndroidVerifiedBoot.testKey()
        func configure(_ serial: String) throws -> (written: Int, allowsUnlock: Bool) {
            let writes = Locked(0)
            let storage = TrackedBlockStorage(try FileBlockStorage(url: disk, readOnly: false)) { range in
                writes.withLock { $0 += range.count }
            }
            defer { storage.close() }
            let allowsUnlock = try AndroidDisks.configureInstance(
                storage, configuration: configuration(serial: serial), signer: signer)
            return (writes.value, allowsUnlock)
        }
        let blank = try configure("ONE")
        #expect(blank.written > 0 && !blank.allowsUnlock)
        let (table, first) = try table(of: disk)
        let protection = try #require(table.partitions.first { name($0, in: table) == "frp" })
        let kept = Int(protection.first) * 512
        #expect(kept == AndroidDisks.resetProtection.lowerBound && protection.blocks == 1 << 11)
        // The guest's bytes, here with a sparse image's magic number first.
        let written =
            Data([0x3A, 0xFF, 0x26, 0xED]) + Data((4..<1 << 20).map { UInt8(truncatingIfNeeded: $0 / 251 + 1) })
        let file = try FileHandle(forUpdating: disk)
        try file.seek(toOffset: UInt64(kept))
        try file.write(contentsOf: written)
        try file.close()
        #expect(try configure("ONE").written == 0, "the same settings change nothing")
        #expect(try configure("TWO").written > 0)
        let second = try Data(contentsOf: disk)
        #expect(Data(second[AndroidDisks.resetProtection]) == written)
        #expect(first.range(of: Data("serialno=ONE".utf8)) != nil && second.range(of: Data("serialno=TWO".utf8)) != nil)
        #expect(second.range(of: Data("serialno=ONE".utf8)) == nil)
    }

    @Test(arguments: [(UInt8(0), false), (1, true), (2, false)])
    func readsTheOEMUnlockSwitchWhereAndroidKeepsIt(byte: UInt8, allows: Bool) throws {
        let disk = folder.appending(path: "instance.img")
        try Data(count: Int(MachineBundle.androidInstanceSize)).write(to: disk)
        let file = try FileHandle(forUpdating: disk)
        try file.seek(toOffset: UInt64(AndroidDisks.resetProtection.upperBound - 1))
        try file.write(contentsOf: [byte])
        try file.close()
        let storage = try FileBlockStorage(url: disk, readOnly: false)
        defer { storage.close() }
        for _ in 0..<2 {
            #expect(
                try AndroidDisks.configureInstance(
                    storage, configuration: configuration(serial: "ONE"), signer: .testKey()) == allows)
        }
    }

    @Test func partitionsABlankDataDiskOnce() throws {
        let disk = folder.appending(path: "data.img")
        #expect(FileManager.default.createFile(atPath: disk.path, contents: nil) && truncate(disk.path, 96 << 20) == 0)
        func partition() throws -> Int {
            let writes = Locked(0)
            let storage = TrackedBlockStorage(try FileBlockStorage(url: disk, readOnly: false)) { range in
                writes.withLock { $0 += range.count }
            }
            defer { storage.close() }
            try AndroidDisks.partitionData(storage)
            return writes.value
        }
        #expect(try partition() == 2 << 20)
        let (table, _) = try table(of: disk)
        #expect(table.partitions.map { name($0, in: table) } == ["metadata", "userdata"])
        #expect(try partition() == 0, "what Android wrote stays")
    }

    @Test func signsWithTheKeyItsImagesAreSignedWith() throws {
        let blob = try AndroidVerifiedBoot.testKey().chain([.init(partition: "uboot_env", rollbackIndexLocation: 1)])
        let auxiliary = Data(blob[(256 + Self.big(blob, 12, 8))...])
        let key = auxiliary[Self.big(blob, 64, 8)...].prefix(Self.big(blob, 72, 8))
        #expect(
            Data(SHA256.hash(data: key)).map { String(format: "%02x", $0) }.joined()
                == "7728e30f50bfa5cea165f473175a08803f6a8346642b5aa10913e9d9e6defef6")
    }

    @Test func keepsAFileThatIsThere() throws {
        let disk = folder.appending(path: "disk.img")
        try Data([1]).write(to: disk)
        #expect(throws: PartitionedImage.Failure.self) { try PartitionedImage(partitions: []).write(to: disk) }
        #expect(try Data(contentsOf: disk) == Data([1]))
    }

    @Test(arguments: [
        AndroidDisksTests.sparse([(0xCAC1, 2, [UInt8](repeating: 1, count: 4096))], blocks: 2),
        AndroidDisksTests.sparse([(0xCAC3, 9, [])], blocks: 2),
        AndroidDisksTests.sparse([(0xCAC3, 1, [])], blocks: 2),
        AndroidDisksTests.sparse([(0xCAC2, 2, [1])], blocks: 2),
        AndroidDisksTests.sparse([(0xBEEF, 2, [])], blocks: 2),
        AndroidDisksTests.sparse([(0xCAC4, 2, [1, 2, 3, 4])], blocks: 2),
        AndroidDisksTests.sparse([(0xCAC1, 2, [UInt8](repeating: 1, count: 8192))], blocks: 2).dropLast(100),
        AndroidDisksTests.sparse([], blocks: 2),
    ])
    func refusesADamagedSparseImage(image: Data) throws {
        let source = folder.appending(path: "source.img")
        try image.write(to: source)
        let disk = PartitionedImage(partitions: [.init(name: "one", content: .file(source))])
        #expect(throws: PartitionedImage.Failure.self) { try disk.write(to: folder.appending(path: "disk.img")) }
    }

    // MARK: - Verified boot

    static func big(_ bytes: Data, _ offset: Int, _ size: Int) -> Int {
        [UInt8](bytes)[offset..<offset + size].reduce(0) { $0 << 8 | Int($1) }
    }

    func isSigned(_ metadata: Data) throws -> Bool {
        let key = try #require(Self.key)
        let blob = Data(metadata)
        #expect(blob.prefix(4) == Data("AVB0".utf8))
        let (authentication, auxiliary) = (Self.big(blob, 12, 8), Self.big(blob, 20, 8))
        #expect(Self.big(blob, 28, 4) == 2, "SHA-256 and RSA of 4096 bits")
        let signed = blob.prefix(256) + blob[(256 + authentication)..<(256 + authentication + auxiliary)]
        let signature = blob[(256 + Self.big(blob, 48, 8))...].prefix(Self.big(blob, 56, 8))
        #expect(blob[256..<288] == Data(SHA256.hash(data: signed)))
        #expect(blob[(256 + authentication + Self.big(blob, 64, 8))...].prefix(Self.big(blob, 72, 8)) == key.publicKey)
        return SecKeyVerifySignature(
            try #require(key.verifying), .rsaSignatureMessagePKCS1v15SHA256, Data(signed) as CFData,
            Data(signature) as CFData, nil)
    }

    @Test func signsAPartition() throws {
        let key = try #require(Self.key)
        let signer = try AndroidVerifiedBoot(pem: key.pem, publicKey: key.publicKey)
        let image = Data("a=b\n".utf8)
        let salt = Data([1, 2, 3])
        let partition = try signer.partition(image, name: "bootconfig", salt: salt)
        #expect(partition.count % 4096 == 0 && partition.prefix(4) == image)
        let footer = Data(partition.suffix(64))
        #expect(footer.prefix(4) == Data("AVBf".utf8) && Self.big(footer, 12, 8) == 4)
        let start = Self.big(footer, 20, 8)
        #expect(start == 4096)
        let blob = Data(partition[start..<start + Self.big(footer, 28, 8)])
        #expect(try isSigned(blob))
        // The hash descriptor: its tag, the image's size, the names' lengths, then name, salt and digest.
        let descriptor = Data(blob[(256 + Self.big(blob, 12, 8))...])
        #expect(Self.big(descriptor, 0, 8) == 2 && Self.big(descriptor, 16, 8) == 4)
        #expect(Self.big(descriptor, 56, 4) == 10 && Self.big(descriptor, 60, 4) == 3)
        #expect(
            descriptor[132..<177] == Data("bootconfig".utf8) + salt + Data(SHA256.hash(data: salt + image)))
    }

    @Test func chainsPartitions() throws {
        let key = try #require(Self.key)
        let signer = try AndroidVerifiedBoot(pem: key.pem, publicKey: key.publicKey)
        let metadata = try signer.chain([
            .init(partition: "uboot_env", rollbackIndexLocation: 1),
            .init(partition: "bootconfig", rollbackIndexLocation: 2),
        ])
        #expect(try isSigned(metadata))
        let descriptors = Data(metadata[(256 + Self.big(metadata, 12, 8))...])
        #expect(Self.big(descriptors, 0, 8) == 4 && Self.big(descriptors, 16, 4) == 1)
        let second = Data(descriptors[(16 + Self.big(descriptors, 8, 8))...])
        #expect(Self.big(second, 0, 8) == 4 && Self.big(second, 16, 4) == 2)
        #expect(second[92..<102] == Data("bootconfig".utf8) && second[102...].prefix(1032) == key.publicKey)
    }

    @Test func refusesAKeyThatIsNone() {
        #expect(throws: AndroidVerifiedBoot.Failure.self) {
            _ = try AndroidVerifiedBoot(pem: "-----BEGIN RSA PRIVATE KEY-----\nAAAA\n", publicKey: Data(count: 1032))
        }
    }

    // MARK: - Boot configuration

    func configuration(serial: String = "OSM1") -> AndroidBootConfiguration {
        AndroidBootConfiguration(settings: .init(serialNumber: serial, memorySize: 4 << 30, density: 320))
    }

    @Test func writesTheBootConfiguration() throws {
        let text = String(decoding: try configuration().bootconfig(), as: UTF8.self)
        #expect(text.contains("androidboot.serialno=OSM1\n") && text.contains("androidboot.ddr_size=4096MB\n"))
        #expect(
            text.contains(
                "androidboot.vendor.apex.com.android.hardware.keymint=com.android.hardware.keymint.rust_nonsecure\n"))
        #expect(text.contains("androidboot.cpuvulkan.version=4202496\n"))
        #expect(text.contains("androidboot.opengles.version=196609\n"))
        let keys = configuration().values.map(\.key)
        #expect(Set(keys).count == keys.count)
    }

    // The kernel refuses a list with a key twice.
    @Test func aTrialValueReplacesTheUsualOne() {
        var settings = configuration().settings
        settings.trial = ["hardware.egl": "other", "qemu": "1"]
        let values = AndroidBootConfiguration(settings: settings).values
        #expect(values.filter { $0.key == "androidboot.hardware.egl" }.map(\.value) == ["other"])
        #expect(values.last?.key == "androidboot.qemu")
    }

    @Test(arguments: ["", "a b", "a\nb=c", "a;b", "a#b"]) func refusesAValueThatEndsItsLine(serial: String) {
        #expect(throws: AndroidBootConfiguration.Failure.badValue("androidboot.serialno")) {
            _ = try configuration(serial: serial).bootconfig()
        }
    }

    @Test func writesTheEnvironment() throws {
        let block = [UInt8](try configuration().environment())
        #expect(block.count == 4096)
        #expect(Array(block.prefix(4)) == AML.bytes(CRC32.checksum(Array(block[4...]))))
        let variables = String(decoding: block[4...].prefix { $0 != 0xFF }, as: UTF8.self)
        #expect(variables.hasSuffix("\0\0") && variables.contains("\0uenvcmd=setenv bootargs "))
        #expect(variables.contains("earlycon=pl011,mmio32,0x9000000"))
    }
}

@Suite(.timeLimit(.minutes(1))) struct AndroidServiceTests {
    let answers = Locked<[UInt8]>([])
    let lock = AndroidOemLock()

    var lockService: AndroidService { lock.service { [answers] bytes in answers.withLock { $0 += bytes } } }

    func ask(_ service: AndroidService, _ bytes: [UInt8], expecting count: Int = 9) async throws -> [UInt8] {
        answers.withLock { $0 = [] }
        // The bootloader writes a byte at a time.
        for byte in bytes {
            withUnsafeBytes(of: byte) { service.read($0) }
        }
        let deadline = ContinuousClock.now + .seconds(5)
        while answers.value.count < count, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(1))
        }
        return answers.value
    }

    static func request(_ field: UInt32, _ value: UInt8? = nil) -> [UInt8] {
        AML.bytes(field) + AML.bytes(UInt32(value == nil ? 0 : 1)) + (value.map { [$0] } ?? [])
    }

    static func answer(_ field: UInt32, _ value: UInt8) -> [UInt8] {
        AML.bytes(field | 1 << 31) + AML.bytes(UInt32(1)) + [value]
    }

    @Test func saysItIsLocked() async throws {
        let service = lockService
        #expect(try await ask(service, Self.request(3)) == Self.answer(3, 1))
        #expect(try await ask(service, Self.request(2)) == Self.answer(2, 0), "not allowed to unlock")
    }

    @Test func unlocksOnlyWhenAllowed() async throws {
        let service = lockService
        #expect(try await ask(service, Self.request(3, 0)) == Self.answer(3, 0))
        #expect(lock.settings.isLocked)
        #expect(try await ask(service, Self.request(1, 1)) == Self.answer(1, 1))
        #expect(try await ask(service, Self.request(3, 0)) == Self.answer(3, 1))
        #expect(!lock.settings.isLocked)
    }

    @Test func dropsWhatIsNoRequest() async throws {
        let service = lockService
        #expect(try await ask(service, AML.bytes(UInt32(77)) + AML.bytes(UInt32(9000)), expecting: 0).isEmpty)
        #expect(try await ask(service, Self.request(3)) == Self.answer(3, 1))
    }

    @Test func listsAPhonesSensorsThenReports() async throws {
        let reports = Locked(Data())
        let sensors = AndroidSensors(interval: .milliseconds(10)) { bytes in reports.withLock { $0 = bytes } }
        let service = sensors.service { [answers] bytes in answers.withLock { $0 += bytes } }
        let list = Array("list-sensors".utf8)
        #expect(!sensors.isReporting)
        #expect(
            try await ask(service, AML.bytes(UInt32(1)) + AML.bytes(UInt32(list.count)) + list, expecting: 12)
                == AML.bytes(UInt32(2) | 1 << 31) + AML.bytes(UInt32(4)) + Array("503\n".utf8))
        let deadline = ContinuousClock.now + .seconds(5)
        while reports.value.isEmpty, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(1))
        }
        let first = Array("acceleration:0:9.80665:0\n".utf8)
        #expect(reports.value.starts(with: AML.bytes(UInt32(2) | 1 << 31) + AML.bytes(UInt32(first.count)) + first))
        #expect(reports.value.contains(Data("proximity:1\n".utf8)), "or the lock screen takes no touch")
        sensors.stop()
        #expect(!sensors.isReporting)
    }

    @Test func keepsTheLockAndTheReportsOverASave() {
        let services = AndroidServices(lock: .init(), reply: { _, _ in }, report: { _, _ in })
        let saved = AndroidServices.SavedState(
            lock: .init(allowedByDevice: true, isLocked: false), reportsSensors: true)
        services.restore(saved)
        #expect(services.saved == saved)
        services.reset()
        #expect(services.saved == .init(lock: saved.lock, reportsSensors: false))
        services.stop()
    }

    func location(_ place: AndroidLocation?) -> AndroidLocationService {
        AndroidLocationService(
            place: place, now: { Date(timeIntervalSince1970: 1_800_000_000.5) },
            reply: { [answers] bytes in answers.withLock { $0 += bytes } })
    }

    func write(_ text: String, to service: AndroidLocationService) {
        Array(text.utf8).withUnsafeBytes { service.read($0) }
    }

    func answer(expecting count: Int) async throws -> String {
        let deadline = ContinuousClock.now + .seconds(5)
        while answers.value.count < count, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(1))
        }
        return String(decoding: answers.value, as: UTF8.self)
    }

    static let fix = "Fix,GPS,10.7769,-106.7009,12.0,0,5.0,0,1800000000500,0,0,0\n\n\n\n"

    @Test func answersWithAFixedPlace() async throws {
        let place = try #require(AndroidLocation(latitude: 10.7769, longitude: -106.7009, altitude: 12))
        let service = location(place)
        // The terminal's echo of the last answer comes before the next command, and a write may end inside one.
        write("Fix,GPS,1\r\nCMD_GET_LOC", to: service)
        #expect(answers.value.isEmpty)
        write("ATION", to: service)
        #expect(try await answer(expecting: Self.fix.utf8.count) == Self.fix)
        write("CMD_GET_LOCATION", to: service)
        #expect(try await answer(expecting: 2 * Self.fix.utf8.count) == Self.fix + Self.fix)
    }

    @Test func saysNothingWithoutAPlace() async throws {
        let place = try #require(AndroidLocation(latitude: 10.7769, longitude: -106.7009, altitude: 12))
        let service = location(nil)
        write("CMD_GET_LOCATION", to: service)
        write("CMD_GET_", to: service)
        service.reset()
        service.set(place)
        write("LOCATION", to: service)
        write("CMD_GET_LOCATION", to: service)
        #expect(try await answer(expecting: Self.fix.utf8.count) == Self.fix, "only the last command had a place")
    }

    @Test(arguments: [(90.1, 0.0), (0, -180.5), (.nan, 0), (0, .infinity)])
    func refusesAPlaceOffTheGlobe(latitude: Double, longitude: Double) {
        #expect(AndroidLocation(latitude: latitude, longitude: longitude) == nil)
    }
}
