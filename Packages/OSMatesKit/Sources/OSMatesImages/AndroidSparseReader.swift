import Foundation
import OSMatesDomain

// Android's sparse image format (system/core/libsparse, sparse_format.h) read forward from an untrusted stream: a
// chunk never passes the size its header gives.
struct AndroidSparseReader {
    enum Failure: Error, Equatable {
        case damaged
        case tooLarge
    }

    private static let magic: [UInt8] = [0x3A, 0xFF, 0x26, 0xED]
    private static let headerSize = 28
    private static let chunkHeaderSize = 12
    private static let longestHeader = 4096
    private static let piece = 1 << 20

    private let source: ByteSource
    private let blockSize: UInt64
    private let blocks: UInt64
    private let chunks: UInt32
    private let chunkHeaderSize: Int

    var size: UInt64 { blocks * blockSize }

    // Nil, with nothing read, for a stream of another format.
    init?(_ source: ByteSource, largest: UInt64) throws {
        guard try source.peek(upTo: Self.magic.count).elementsEqual(Self.magic) else { return nil }
        guard let data = try source.read(exactly: Self.headerSize) else { throw Failure.damaged }
        let header = [UInt8](data)
        let headerSize = Int(LittleEndian.read16(header, 8))
        self.source = source
        chunkHeaderSize = Int(LittleEndian.read16(header, 10))
        blockSize = UInt64(LittleEndian.read32(header, 12))
        blocks = UInt64(LittleEndian.read32(header, 16))
        chunks = LittleEndian.read32(header, 20)
        guard LittleEndian.read16(header, 4) == 1, (Self.headerSize...Self.longestHeader).contains(headerSize),
            (Self.chunkHeaderSize...Self.longestHeader).contains(chunkHeaderSize),
            blockSize >= 1024, blockSize % 1024 == 0, blockSize <= 1 << 20
        else { throw Failure.damaged }
        guard blocks * blockSize <= largest else { throw Failure.tooLarge }
        try source.skip(UInt64(headerSize - Self.headerSize))
    }

    // Reads the stream to its end. `write` gets what isn't a hole.
    func expand(_ write: (Data, UInt64) throws -> Void) throws {
        var block: UInt64 = 0
        for _ in 0..<chunks {
            guard let data = try source.read(exactly: chunkHeaderSize) else { throw Failure.damaged }
            let header = [UInt8](data)
            let count = UInt64(LittleEndian.read32(header, 4))
            guard count <= blocks - block, LittleEndian.read32(header, 8) >= UInt32(chunkHeaderSize) else {
                throw Failure.damaged
            }
            let stored = UInt64(LittleEndian.read32(header, 8)) - UInt64(chunkHeaderSize)
            let start = block * blockSize
            let length = count * blockSize
            switch LittleEndian.read16(header, 0) {
            case 0xCAC1:
                guard stored == length else { throw Failure.damaged }
                var done: UInt64 = 0
                while done < length {
                    guard let data = try source.read(upTo: Int(min(UInt64(Self.piece), length - done))) else {
                        throw Failure.damaged
                    }
                    try write(data, start + done)
                    done += UInt64(data.count)
                }
            case 0xCAC2:
                guard stored == 4, let word = try source.read(exactly: 4) else { throw Failure.damaged }
                guard word.contains(where: { $0 != 0 }) else { break }
                let words = [UInt32](
                    repeating: word.withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) },
                    count: Int(min(UInt64(Self.piece), length)) / 4)
                let piece = words.withUnsafeBytes { Data($0) }
                for offset in stride(from: 0, to: length, by: Self.piece) {
                    try write(piece.prefix(Int(min(UInt64(Self.piece), length - offset))), start + offset)
                }
            case 0xCAC3:
                guard stored == 0 else { throw Failure.damaged }
            // A CRC-32 of the image, which libsparse writes only when asked; the zip has its own.
            case 0xCAC4:
                guard stored == 4, count == 0 else { throw Failure.damaged }
                try source.skip(4)
            default:
                throw Failure.damaged
            }
            block += count
        }
        guard block == blocks, try source.read(upTo: 1) == nil else { throw Failure.damaged }
    }
}
