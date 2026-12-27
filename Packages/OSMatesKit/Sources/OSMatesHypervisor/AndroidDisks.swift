import Darwin
import Foundation
import OSMatesDomain

// The three disks of an Android machine, each one raw image with a partition table, in this order: the image's
// partitions, whose boot slots start alike and which an update replaces; the ones the host writes for this machine; and
// the person's data. The bootloader reads the first two, and Android finds each partition by its name (ADR-0296).
enum AndroidDisks {
    // The parts of the image, by the partition they fill.
    static let slotted = [
        "boot", "init_boot", "pvmfw", "vbmeta", "vbmeta_system", "vbmeta_system_dlkm", "vbmeta_vendor_dlkm",
        "vendor_boot",
    ]
    // libavb reads this much of a metadata partition.
    static let metadataSize: UInt64 = 64 << 10

    // No file of these may exist. The holes of the sparse images stay holes.
    static func writeSystem(images: URL, to url: URL) throws {
        func image(_ name: String) -> URL { images.appending(path: "\(name).img") }
        var partitions: [PartitionedImage.Partition] = []
        for name in slotted {
            let content = PartitionedImage.Content.file(image(name))
            let minimum = name.hasPrefix("vbmeta") ? metadataSize : 0
            for slot in ["_a", "_b"] {
                partitions.append(.init(name: name + slot, content: content, minimumSize: minimum))
            }
        }
        partitions += [
            .init(name: "misc", content: .blank, minimumSize: 1 << 20),
            .init(name: "super", content: .file(image("super"))),
        ]
        try PartitionedImage(partitions: partitions.sorted { $0.name < $1.name }).write(to: url)
    }

    // Blank: the image's fstab lets Android format both at its first start.
    static func writeData(size: UInt64, to url: URL) throws {
        try PartitionedImage(partitions: [
            .init(name: "metadata", content: .blank, minimumSize: 64 << 20),
            .init(name: "userdata", content: .blank, minimumSize: size),
        ]).write(to: url)
    }

    static func writeInstance(configuration: AndroidBootConfiguration, signer: AndroidVerifiedBoot, to url: URL) throws
    {
        func salt() -> Data { Data((0..<32).map { _ in UInt8.random(in: .min ... .max) }) }
        let metadata = try signer.chain([
            .init(partition: "uboot_env", rollbackIndexLocation: 1),
            .init(partition: "bootconfig", rollbackIndexLocation: 2),
        ])
        let environment = try signer.partition(configuration.environment(), name: "uboot_env", salt: salt())
        let bootconfig = try signer.partition(configuration.bootconfig(), name: "bootconfig", salt: salt())
        try PartitionedImage(partitions: [
            .init(name: "uboot_env", content: .data(environment)),
            .init(name: "vbmeta", content: .data(metadata), minimumSize: metadataSize),
            .init(name: "frp", content: .blank, minimumSize: 1 << 20),
            .init(name: "bootconfig", content: .data(bootconfig)),
        ]).write(to: url)
    }
}

// A raw disk image with a GUID partition table (UEFI 2.10, 5.3) and what its partitions start with.
struct PartitionedImage {
    enum Content {
        case blank
        case data(Data)
        // Raw, or an Android sparse image, whose skipped blocks stay holes.
        case file(URL)
    }

    struct Partition {
        var name: String
        var content: Content
        var minimumSize: UInt64 = 0
    }

    enum Failure: Error, Equatable {
        case badPartitions
        case cannot(String, String)
        case badSparseImage(String)
    }

    // Linux filesystem data.
    static let type = UUID(
        uuid: (0x0F, 0xC6, 0x3D, 0xAF, 0x84, 0x83, 0x47, 0x72, 0x8E, 0x79, 0x3D, 0x69, 0xD8, 0x47, 0x7D, 0xE4))
    private static let sector: UInt64 = 512
    private static let alignment: UInt64 = 1 << 20
    private static let entryCount = 128
    private static let entrySize = 128
    // The array's sectors and the header's.
    private static let tableSectors = UInt64(entryCount * entrySize) / sector + 1

    let partitions: [Partition]

    func write(to url: URL) throws {
        guard partitions.count <= Self.entryCount, partitions.allSatisfy({ (1...35).contains($0.name.utf16.count) })
        else {
            throw Failure.badPartitions
        }
        let descriptor = open(url.path, O_RDWR | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw Failure.cannot("create \(url.path)", String(cString: strerror(errno))) }
        defer { Darwin.close(descriptor) }
        let output = ImageOutput(descriptor: descriptor, path: url.path)
        var next = Self.alignment
        var entries: [UInt8] = []
        var starts: [UInt64] = []
        for partition in partitions {
            let size = Self.aligned(max(try Self.size(of: partition.content), partition.minimumSize, 1), to: 4096)
            entries += Self.entry(partition.name, first: next / Self.sector, last: (next + size) / Self.sector - 1)
            starts.append(next)
            next = Self.aligned(next + size, to: Self.alignment)
        }
        entries += [UInt8](repeating: 0, count: Self.entryCount * Self.entrySize - entries.count)
        let sectors = Self.aligned(next + Self.tableSectors * Self.sector, to: Self.alignment) / Self.sector
        // At its size first: APFS fills the gap a write leaves past the end of a file.
        guard ftruncate(descriptor, off_t(sectors * Self.sector)) == 0 else {
            throw Failure.cannot("write \(url.path)", String(cString: strerror(errno)))
        }
        for (partition, start) in zip(partitions, starts) {
            try Self.write(partition.content, to: output, at: start)
        }
        let disk = UUID()
        func header(primary: Bool) -> [UInt8] {
            Self.header(sectors: sectors, disk: disk, isPrimary: primary, entriesChecksum: CRC32.checksum(entries))
        }
        try output.write(Self.protectiveRecord(sectors: sectors) + header(primary: true) + entries, at: 0)
        try output.write(entries + header(primary: false), at: (sectors - Self.tableSectors) * Self.sector)
        guard fsync(descriptor) == 0 else {
            throw Failure.cannot("write \(url.path)", String(cString: strerror(errno)))
        }
    }

    private static func aligned(_ value: UInt64, to unit: UInt64) -> UInt64 {
        (value + unit - 1) / unit * unit
    }

    private static func entry(_ name: String, first: UInt64, last: UInt64) -> [UInt8] {
        let text = name.utf16.flatMap { AML.bytes($0) }
        return type.mixedEndianBytes + UUID().mixedEndianBytes + AML.bytes(first) + AML.bytes(last)
            + AML.bytes(UInt64(0)) + text + [UInt8](repeating: 0, count: 72 - text.count)
    }

    private static func protectiveRecord(sectors: UInt64) -> [UInt8] {
        var block = [UInt8](repeating: 0, count: Int(sector))
        let size = UInt32(min(sectors - 1, UInt64(UInt32.max)))
        block.replaceSubrange(
            446..<462, with: [0, 0, 2, 0, 0xEE, 0xFF, 0xFF, 0xFF] + AML.bytes(UInt32(1)) + AML.bytes(size))
        block.replaceSubrange(510..<512, with: [0x55, 0xAA])
        return block
    }

    private static func header(sectors: UInt64, disk: UUID, isPrimary: Bool, entriesChecksum: UInt32) -> [UInt8] {
        let (first, last) = (UInt64(1), sectors - 1)
        let array = isPrimary ? 2 : sectors - tableSectors
        var fields = Array("EFI PART".utf8) + AML.bytes(UInt32(0x1_0000)) + AML.bytes(UInt32(92))
        fields += AML.bytes(UInt64(0)) + AML.bytes(isPrimary ? first : last) + AML.bytes(isPrimary ? last : first)
        fields += AML.bytes(1 + tableSectors) + AML.bytes(sectors - tableSectors - 1) + disk.mixedEndianBytes
        fields += AML.bytes(array) + AML.bytes(UInt32(entryCount)) + AML.bytes(UInt32(entrySize))
        fields += AML.bytes(entriesChecksum)
        fields.replaceSubrange(16..<20, with: AML.bytes(CRC32.checksum(fields)))
        return fields + [UInt8](repeating: 0, count: Int(sector) - fields.count)
    }

    private static func size(of content: Content) throws -> UInt64 {
        switch content {
        case .blank: 0
        case .data(let data): UInt64(data.count)
        case .file(let url):
            try reading(url) { input in try AndroidSparseImage(input)?.size ?? input.size() }
        }
    }

    private static func write(_ content: Content, to output: ImageOutput, at offset: UInt64) throws {
        switch content {
        case .blank:
            break
        case .data(let data):
            try output.write([UInt8](data), at: offset)
        case .file(let url):
            try reading(url) { input in
                if let sparse = try AndroidSparseImage(input) {
                    try sparse.expand(to: output, at: offset)
                } else {
                    try input.copy(0..<input.size(), to: output, at: offset)
                }
            }
        }
    }

    private static func reading<Result>(_ url: URL, _ body: (ImageInput) throws -> Result) throws -> Result {
        let descriptor = open(url.path, O_RDONLY | O_CLOEXEC)
        guard descriptor >= 0 else { throw Failure.cannot("open \(url.path)", String(cString: strerror(errno))) }
        defer { Darwin.close(descriptor) }
        return try body(ImageInput(descriptor: descriptor, path: url.path))
    }
}

struct ImageInput {
    let descriptor: Int32
    let path: String

    func size() throws -> UInt64 {
        var status = stat()
        guard fstat(descriptor, &status) == 0 else { throw failure() }
        return UInt64(max(0, status.st_size))
    }

    func failure(_ reason: String? = nil) -> PartitionedImage.Failure {
        .cannot("read \(path)", reason ?? String(cString: strerror(errno)))
    }

    func read(_ count: Int, at offset: UInt64) throws -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: count)
        var done = 0
        while done < count {
            let result = bytes.withUnsafeMutableBytes {
                pread(descriptor, $0.baseAddress?.advanced(by: done), count - done, off_t(offset + UInt64(done)))
            }
            if result < 0, errno == EINTR { continue }
            guard result >= 0 else { throw failure() }
            guard result > 0 else { throw failure("it ends early") }
            done += result
        }
        return bytes
    }

    func copy(_ range: Range<UInt64>, to output: ImageOutput, at offset: UInt64) throws {
        var position = range.lowerBound
        while position < range.upperBound {
            let bytes = try read(Int(min(1 << 20, range.upperBound - position)), at: position)
            try output.write(bytes, at: offset + position - range.lowerBound)
            position += UInt64(bytes.count)
        }
    }
}

struct ImageOutput {
    let descriptor: Int32
    let path: String
    private static let piece = 64 << 10

    private static func isZero(_ bytes: UnsafeRawBufferPointer) -> Bool {
        guard let base = bytes.baseAddress, bytes[0] == 0 else { return bytes.isEmpty }
        return memcmp(base, base + 1, bytes.count - 1) == 0
    }

    // Into a new file: a piece of zeros stays a hole.
    func write(_ bytes: [UInt8], at offset: UInt64) throws {
        try bytes.withUnsafeBytes { buffer in
            for start in stride(from: 0, to: buffer.count, by: Self.piece) {
                let piece = UnsafeRawBufferPointer(rebasing: buffer[start..<min(start + Self.piece, buffer.count)])
                guard !Self.isZero(piece) else { continue }
                var done = 0
                while done < piece.count {
                    let result = pwrite(
                        descriptor, piece.baseAddress?.advanced(by: done), piece.count - done,
                        off_t(offset + UInt64(start + done)))
                    if result < 0, errno == EINTR { continue }
                    guard result > 0 else {
                        throw PartitionedImage.Failure.cannot("write \(path)", String(cString: strerror(errno)))
                    }
                    done += result
                }
            }
        }
    }
}

// Android's sparse image format (system/core/libsparse, sparse_format.h), as untrusted input: every chunk is bounded by
// the file and by the size the header gives.
struct AndroidSparseImage {
    private static let magic: UInt32 = 0xED26_FF3A
    private static let headerSize = 28
    private static let chunkHeaderSize = 12
    static let largest: UInt64 = 1 << 40

    private enum Chunk {
        static let raw: UInt16 = 0xCAC1
        static let fill: UInt16 = 0xCAC2
        static let skip: UInt16 = 0xCAC3
        static let checksum: UInt16 = 0xCAC4
    }

    private let input: ImageInput
    private let blockSize: UInt64
    private let blocks: UInt64
    private let chunks: UInt32
    private let firstChunk: UInt64
    private let chunkHeader: UInt64

    var size: UInt64 { blocks * blockSize }

    // Nil for an image of another format.
    init?(_ input: ImageInput) throws {
        guard try input.size() >= UInt64(Self.headerSize) else { return nil }
        let header = try input.read(Self.headerSize, at: 0)
        guard Self.read32(header, 0) == Self.magic else { return nil }
        self.input = input
        blockSize = UInt64(Self.read32(header, 12))
        blocks = UInt64(Self.read32(header, 16))
        chunks = Self.read32(header, 20)
        firstChunk = UInt64(Self.read16(header, 8))
        chunkHeader = UInt64(Self.read16(header, 10))
        guard Self.read16(header, 4) == 1, firstChunk >= UInt64(Self.headerSize),
            chunkHeader >= UInt64(Self.chunkHeaderSize), blockSize >= 1024, blockSize % 1024 == 0,
            blockSize <= 1 << 20, blocks * blockSize <= Self.largest
        else { throw PartitionedImage.Failure.badSparseImage("its header is damaged") }
    }

    func expand(to output: ImageOutput, at offset: UInt64) throws {
        var position = firstChunk
        var block: UInt64 = 0
        for _ in 0..<chunks {
            let header = try input.read(Self.chunkHeaderSize, at: position)
            let count = UInt64(Self.read32(header, 4))
            let total = UInt64(Self.read32(header, 8))
            let data = position + chunkHeader
            let target = offset + block * blockSize
            guard total >= chunkHeader, count <= blocks - block else { throw damaged }
            switch Self.read16(header, 0) {
            case Chunk.raw:
                guard total == chunkHeader + count * blockSize else { throw damaged }
                try input.copy(data..<data + count * blockSize, to: output, at: target)
            case Chunk.fill:
                guard total == chunkHeader + 4 else { throw damaged }
                try fill(count * blockSize, with: try input.read(4, at: data), to: output, at: target)
            case Chunk.skip:
                break
            case Chunk.checksum:
                guard count == 0 else { throw damaged }
            default:
                throw damaged
            }
            block += count
            position += total
        }
        guard block == blocks else { throw damaged }
    }

    private var damaged: PartitionedImage.Failure { .badSparseImage("a chunk is damaged") }

    private func fill(_ count: UInt64, with word: [UInt8], to output: ImageOutput, at offset: UInt64) throws {
        guard word.contains(where: { $0 != 0 }) else { return }
        let piece = Array(repeatElement(word, count: Int(min(count, 1 << 20)) / 4).joined())
        var done: UInt64 = 0
        while done < count {
            let part = Array(piece.prefix(Int(min(count - done, UInt64(piece.count)))))
            try output.write(part, at: offset + done)
            done += UInt64(part.count)
        }
    }

    private static func read16(_ bytes: [UInt8], _ offset: Int) -> UInt16 {
        UInt16(bytes[offset]) | UInt16(bytes[offset + 1]) << 8
    }

    private static func read32(_ bytes: [UInt8], _ offset: Int) -> UInt32 {
        UInt32(read16(bytes, offset)) | UInt32(read16(bytes, offset + 2)) << 16
    }
}
