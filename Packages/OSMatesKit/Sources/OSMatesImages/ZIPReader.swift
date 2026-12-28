import Compression
import Foundation
import OSMatesDomain
import zlib

// A ZIP archive read with pread (APPNOTE.TXT 6.3.10): stored and deflated entries, ZIP64 sizes, no encryption and no
// parts. Its names and numbers are untrusted: every entry's bytes lie before the directory, apart from every other's.
struct ZIPReader {
    struct Entry: Hashable {
        var name: String
        var size: UInt64
        fileprivate var checksum: UInt32
        fileprivate var isDeflated: Bool
        fileprivate var data: Range<UInt64>
    }

    static let mostEntries = 1024
    static let largestDirectory: UInt64 = 1 << 20
    static let longestName = 255

    private static let endSize = 22
    private static let locatorSize = 20
    private static let end64Size = 56
    private static let centralSize = 46
    private static let localSize = 30

    let entries: [String: Entry]
    private let input: ImageInput

    init(_ input: ImageInput) throws {
        self.input = input
        let directory = try Self.directory(of: input)
        let bytes = [UInt8](
            try Self.read(input, at: directory.range.lowerBound, count: UInt64(directory.range.count)))
        var entries: [String: Entry] = [:]
        // By lowercase name: on the Mac's file system they would be one file.
        var names: Set<String> = []
        var taken: [Range<UInt64>] = []
        var offset = 0
        for _ in 0..<directory.count {
            let central = try Central(bytes, at: &offset)
            guard names.insert(central.name.lowercased()).inserted else { throw ZIPProblem.duplicateName }
            let data = try Self.data(of: central, in: input, before: directory.range.lowerBound)
            taken.append(central.offset..<data.upperBound)
            entries[central.name] = Entry(
                name: central.name, size: central.size, checksum: central.checksum, isDeflated: central.isDeflated,
                data: data)
        }
        guard offset == bytes.count else { throw ZIPProblem.malformed }
        taken.sort { $0.lowerBound < $1.lowerBound }
        for (one, next) in zip(taken, taken.dropFirst()) where one.upperBound > next.lowerBound {
            throw ZIPProblem.overlapping
        }
        self.entries = entries
    }

    // The entry's bytes, exactly as many as the directory says; the read after the last checks their CRC-32.
    func source(of entry: Entry) throws -> ByteSource {
        let stream = try ZIPEntryStream(input, data: entry.data, isDeflated: entry.isDeflated)
        var left = entry.size
        var checksum: UInt = crc32(0, nil, 0)
        var ended = false
        return ByteSource { count in
            guard !ended else { return nil }
            guard let chunk = try stream.read(upTo: count) else {
                guard left == 0 else { throw ZIPProblem.malformed }
                guard checksum == UInt(entry.checksum) else { throw ZIPProblem.checksum }
                ended = true
                return nil
            }
            guard UInt64(chunk.count) <= left else { throw ZIPProblem.malformed }
            left -= UInt64(chunk.count)
            checksum = chunk.withUnsafeBytes {
                crc32_z(checksum, $0.bindMemory(to: UInt8.self).baseAddress, $0.count)
            }
            return chunk
        }
    }

    // MARK: - The directory

    private struct Central {
        var name: String
        var flags: UInt16
        var method: UInt16
        var checksum: UInt32
        var compressed: UInt64
        var size: UInt64
        var offset: UInt64

        var isDeflated: Bool { method == 8 }

        init(_ bytes: [UInt8], at position: inout Int) throws {
            guard bytes.count - position >= ZIPReader.centralSize,
                LittleEndian.read32(bytes, position) == 0x0201_4B50
            else { throw ZIPProblem.malformed }
            let start = position
            flags = LittleEndian.read16(bytes, start + 8)
            method = LittleEndian.read16(bytes, start + 10)
            checksum = LittleEndian.read32(bytes, start + 16)
            compressed = UInt64(LittleEndian.read32(bytes, start + 20))
            size = UInt64(LittleEndian.read32(bytes, start + 24))
            let nameLength = Int(LittleEndian.read16(bytes, start + 28))
            let extraLength = Int(LittleEndian.read16(bytes, start + 30))
            let commentLength = Int(LittleEndian.read16(bytes, start + 32))
            var disk = UInt32(LittleEndian.read16(bytes, start + 34))
            offset = UInt64(LittleEndian.read32(bytes, start + 42))
            let extra = start + ZIPReader.centralSize + nameLength
            position = extra + extraLength + commentLength
            guard position <= bytes.count else { throw ZIPProblem.malformed }
            name = try ZIPReader.name(bytes[(extra - nameLength)..<extra])
            try readZIP64(bytes, extra..<extra + extraLength, disk: &disk)
            // Encrypted, patched data, strong encryption, masked headers.
            guard flags & 0x2061 == 0, method == 0 || method == 8, disk == 0 else { throw ZIPProblem.unsupported }
            guard isDeflated || compressed == size else { throw ZIPProblem.malformed }
        }

        // The 64-bit sizes of the fields that are all ones, in this order (4.5.3).
        private mutating func readZIP64(_ bytes: [UInt8], _ extra: Range<Int>, disk: inout UInt32) throws {
            guard size == 0xFFFF_FFFF || compressed == 0xFFFF_FFFF || offset == 0xFFFF_FFFF || disk == 0xFFFF else {
                return
            }
            var position = extra.lowerBound
            while extra.upperBound - position >= 4 {
                let length = Int(LittleEndian.read16(bytes, position + 2))
                let field = position + 4..<position + 4 + length
                guard field.upperBound <= extra.upperBound else { throw ZIPProblem.malformed }
                guard LittleEndian.read16(bytes, position) == 0x0001 else {
                    position = field.upperBound
                    continue
                }
                var next = field.lowerBound
                func take(_ width: Int) throws -> Int {
                    guard field.upperBound - next >= width else { throw ZIPProblem.malformed }
                    defer { next += width }
                    return next
                }
                if size == 0xFFFF_FFFF { size = LittleEndian.read64(bytes, try take(8)) }
                if compressed == 0xFFFF_FFFF { compressed = LittleEndian.read64(bytes, try take(8)) }
                if offset == 0xFFFF_FFFF { offset = LittleEndian.read64(bytes, try take(8)) }
                if disk == 0xFFFF { disk = LittleEndian.read32(bytes, try take(4)) }
                return
            }
            throw ZIPProblem.malformed
        }
    }

    // Where the directory is, from the record at the file's very end, whose comment runs to it.
    private static func directory(of input: ImageInput) throws -> (range: Range<UInt64>, count: Int) {
        guard input.size >= UInt64(endSize) else { throw ZIPProblem.notAnArchive }
        let length = Int(min(input.size, UInt64(endSize + 0xFFFF)))
        let tailStart = input.size - UInt64(length)
        let tail = [UInt8](try read(input, at: tailStart, count: UInt64(length)))
        guard
            let end = stride(from: length - endSize, through: 0, by: -1).first(where: {
                tail[$0] == 0x50 && LittleEndian.read32(tail, $0) == 0x0605_4B50
                    && $0 + endSize + Int(LittleEndian.read16(tail, $0 + 20)) == length
            })
        else {
            let head = [UInt8](try input.read(at: 0, count: 4))
            throw head == [0x50, 0x4B, 3, 4] ? ZIPProblem.truncated : ZIPProblem.notAnArchive
        }
        var limit = tailStart + UInt64(end)
        var count = UInt64(LittleEndian.read16(tail, end + 10))
        var size = UInt64(LittleEndian.read32(tail, end + 12))
        var offset = UInt64(LittleEndian.read32(tail, end + 16))
        let disks = [LittleEndian.read16(tail, end + 4), LittleEndian.read16(tail, end + 6)]
        if let record = try end64(input, before: limit) {
            // A field short enough for the old record says the same in both.
            guard count == 0xFFFF || count == record.count, size == 0xFFFF_FFFF || size == record.size,
                offset == 0xFFFF_FFFF || offset == record.offset, disks.allSatisfy({ $0 == 0 || $0 == 0xFFFF })
            else { throw ZIPProblem.malformed }
            (count, size, offset, limit) = (record.count, record.size, record.offset, record.start)
        } else {
            guard disks == [0, 0], LittleEndian.read16(tail, end + 8) == LittleEndian.read16(tail, end + 10) else {
                throw ZIPProblem.unsupported
            }
        }
        guard count <= UInt64(mostEntries), size <= largestDirectory else { throw ZIPProblem.tooLarge }
        guard offset <= limit, size == limit - offset else { throw ZIPProblem.malformed }
        return (offset..<limit, Int(count))
    }

    private struct End64 {
        var start: UInt64
        var count: UInt64
        var size: UInt64
        var offset: UInt64
    }

    // The ZIP64 record its locator points to, right before the old one; nil for an archive without it.
    private static func end64(_ input: ImageInput, before end: UInt64) throws -> End64? {
        guard end >= UInt64(locatorSize) else { return nil }
        let locatorStart = end - UInt64(locatorSize)
        let locator = [UInt8](try read(input, at: locatorStart, count: UInt64(locatorSize)))
        guard LittleEndian.read32(locator, 0) == 0x0706_4B50 else { return nil }
        let start = LittleEndian.read64(locator, 8)
        guard LittleEndian.read32(locator, 4) == 0, LittleEndian.read32(locator, 16) <= 1 else {
            throw ZIPProblem.unsupported
        }
        guard locatorStart >= UInt64(end64Size), start <= locatorStart - UInt64(end64Size) else {
            throw ZIPProblem.malformed
        }
        let record = [UInt8](try read(input, at: start, count: UInt64(end64Size)))
        guard LittleEndian.read32(record, 0) == 0x0606_4B50,
            LittleEndian.read64(record, 4) == locatorStart - start - 12
        else { throw ZIPProblem.malformed }
        guard LittleEndian.read32(record, 16) == 0, LittleEndian.read32(record, 20) == 0,
            LittleEndian.read64(record, 24) == LittleEndian.read64(record, 32)
        else { throw ZIPProblem.unsupported }
        return End64(
            start: start, count: LittleEndian.read64(record, 32), size: LittleEndian.read64(record, 40),
            offset: LittleEndian.read64(record, 48))
    }

    // The entry's data, behind a local header that agrees with the directory.
    private static func data(of central: Central, in input: ImageInput, before end: UInt64) throws -> Range<UInt64> {
        guard end >= UInt64(localSize), central.offset <= end - UInt64(localSize) else { throw ZIPProblem.malformed }
        let header = [UInt8](try read(input, at: central.offset, count: UInt64(localSize)))
        let flags = LittleEndian.read16(header, 6)
        guard LittleEndian.read32(header, 0) == 0x0403_4B50, flags & 0x2069 == central.flags & 0x2069,
            LittleEndian.read16(header, 8) == central.method
        else { throw ZIPProblem.malformed }
        // Bit 3 leaves the checksum and sizes to a descriptor behind the data.
        guard flags & 8 != 0 || LittleEndian.read32(header, 14) == central.checksum else { throw ZIPProblem.malformed }
        let nameLength = UInt64(LittleEndian.read16(header, 26))
        let extraLength = UInt64(LittleEndian.read16(header, 28))
        guard nameLength == UInt64(central.name.utf8.count) else { throw ZIPProblem.malformed }
        let start = central.offset + UInt64(localSize) + nameLength + extraLength
        guard start <= end, central.compressed <= end - start else { throw ZIPProblem.malformed }
        let name = try read(input, at: central.offset + UInt64(localSize), count: nameLength)
        guard name.elementsEqual(central.name.utf8) else { throw ZIPProblem.malformed }
        return start..<start + central.compressed
    }

    private static func name(_ bytes: ArraySlice<UInt8>) throws -> String {
        guard (1...longestName).contains(bytes.count), let name = String(validating: bytes, as: UTF8.self),
            !name.utf8.contains(where: {
                $0 < 0x20 || $0 == 0x7F || $0 == UInt8(ascii: "\\") || $0 == UInt8(ascii: ":")
            }
            ), !name.hasPrefix("/"),
            !name.split(separator: "/", omittingEmptySubsequences: false).contains(where: { $0 == ".." || $0 == "." })
        else { throw ZIPProblem.unsafeName }
        return name
    }

    private static func read(_ input: ImageInput, at offset: UInt64, count: UInt64) throws -> Data {
        guard count <= largestDirectory else { throw ZIPProblem.tooLarge }
        guard count > 0 else { return Data() }
        let data = try input.read(at: offset, count: Int(count))
        guard UInt64(data.count) == count else { throw ZIPProblem.truncated }
        return data
    }
}

// One entry's stored bytes, or what they inflate to, in pieces.
private final class ZIPEntryStream {
    private static let pieceSize = 256 << 10

    private let input: ImageInput
    private var position: UInt64
    private let end: UInt64
    private let stream: UnsafeMutablePointer<compression_stream>?
    private let source = UnsafeMutablePointer<UInt8>.allocate(capacity: pieceSize)
    private var ended = false

    init(_ input: ImageInput, data: Range<UInt64>, isDeflated: Bool) throws {
        self.input = input
        position = data.lowerBound
        end = data.upperBound
        guard isDeflated else {
            stream = nil
            return
        }
        let stream = UnsafeMutablePointer<compression_stream>.allocate(capacity: 1)
        guard compression_stream_init(stream, COMPRESSION_STREAM_DECODE, COMPRESSION_ZLIB) == COMPRESSION_STATUS_OK
        else {
            stream.deallocate()
            self.stream = nil
            throw ImageError.unpackerFailed("the zip could not be decompressed")
        }
        stream.pointee.src_size = 0
        self.stream = stream
    }

    deinit {
        if let stream {
            compression_stream_destroy(stream)
            stream.deallocate()
        }
        source.deallocate()
    }

    func read(upTo count: Int) throws -> Data? {
        guard let stream else { return try stored(count) }
        guard !ended else { return nil }
        let capacity = min(count, 1 << 20)
        var output = Data(count: capacity)
        let made = try output.withUnsafeMutableBytes { (buffer: UnsafeMutableRawBufferPointer) -> Int in
            guard let base = buffer.bindMemory(to: UInt8.self).baseAddress else { return 0 }
            stream.pointee.dst_ptr = base
            stream.pointee.dst_size = capacity
            while stream.pointee.dst_size > 0 {
                if stream.pointee.src_size == 0, position < end {
                    let piece = try input.read(at: position, count: Int(min(UInt64(Self.pieceSize), end - position)))
                    guard !piece.isEmpty else { throw ZIPProblem.truncated }
                    piece.copyBytes(to: source, count: piece.count)
                    position += UInt64(piece.count)
                    stream.pointee.src_ptr = UnsafePointer(source)
                    stream.pointee.src_size = piece.count
                }
                let before = (stream.pointee.src_size, stream.pointee.dst_size)
                let flags = position == end ? Int32(COMPRESSION_STREAM_FINALIZE.rawValue) : 0
                switch compression_stream_process(stream, flags) {
                // Compression also takes what follows the stream in this piece; the size and checksum still hold.
                case COMPRESSION_STATUS_END:
                    guard stream.pointee.src_size == 0, position == end else { throw ZIPProblem.malformed }
                    ended = true
                    return capacity - stream.pointee.dst_size
                case COMPRESSION_STATUS_OK:
                    guard (stream.pointee.src_size, stream.pointee.dst_size) != before else {
                        throw ZIPProblem.malformed
                    }
                default:
                    throw ZIPProblem.malformed
                }
            }
            return capacity
        }
        return made == 0 ? nil : output.prefix(made)
    }

    private func stored(_ count: Int) throws -> Data? {
        guard position < end else { return nil }
        let piece = try input.read(at: position, count: Int(min(UInt64(min(count, 1 << 20)), end - position)))
        guard !piece.isEmpty else { throw ZIPProblem.truncated }
        position += UInt64(piece.count)
        return piece
    }
}
