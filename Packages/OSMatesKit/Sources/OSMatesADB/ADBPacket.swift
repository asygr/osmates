import Foundation

// A message of the adb protocol (packages/modules/adb, docs/dev/protocol.md): 24 bytes of little-endian words, then
// the payload.
struct ADBPacket: Equatable, Sendable {
    enum Command: UInt32 {
        case connect = 0x4E58_4E43
        case authenticate = 0x4854_5541
        case open = 0x4E45_504F
        case okay = 0x5941_4B4F
        case close = 0x4553_4C43
        case write = 0x4554_5257
        case startTLS = 0x534C_5453
    }

    static let headerSize = 24

    var command: Command
    var first: UInt32
    var second: UInt32
    var payload = Data()

    var encoded: Data {
        // Only a peer older than 0x01000001 reads the sum, which the first message can't know yet.
        let sum = command == .connect ? payload.reduce(UInt32(0)) { $0 &+ UInt32($1) } : 0
        var data = Data(capacity: Self.headerSize + payload.count)
        for word in [command.rawValue, first, second, UInt32(payload.count), sum, ~command.rawValue] {
            data.append(littleEndian: word)
        }
        data.append(payload)
        return data
    }
}

struct ADBPacketReader: Sendable {
    static let maximumPayload = 256 * 1024

    private var buffer = Data()
    private var start = 0

    var waiting: Int { buffer.count - start }

    mutating func append(_ data: Data) {
        if start > 0 {
            buffer = Data(buffer.dropFirst(start))
            start = 0
        }
        buffer.append(data)
    }

    mutating func next() throws -> ADBPacket? {
        guard waiting >= ADBPacket.headerSize else { return nil }
        let word = { [buffer, start] (index: Int) in buffer.littleEndian(UInt32.self, at: start + index * 4) }
        guard let command = ADBPacket.Command(rawValue: word(0)), word(5) == ~command.rawValue else {
            throw ADBProtocolError("a message that isn't adb's")
        }
        guard word(3) <= Self.maximumPayload else {
            throw ADBProtocolError("a message of \(word(3)) bytes")
        }
        let size = Int(word(3))
        guard waiting >= ADBPacket.headerSize + size else { return nil }
        let body = buffer.startIndex + start + ADBPacket.headerSize
        start += ADBPacket.headerSize + size
        return ADBPacket(command: command, first: word(1), second: word(2), payload: Data(buffer[body..<body + size]))
    }
}

struct ADBProtocolError: Error, Equatable {
    let words: String

    init(_ words: String) {
        self.words = words
    }
}

extension Data {
    // The caller checked that the bytes are there.
    func littleEndian<Word: FixedWidthInteger>(_ type: Word.Type, at offset: Int) -> Word {
        self[(startIndex + offset)..<(startIndex + offset + MemoryLayout<Word>.size)].reversed()
            .reduce(0) { $0 << 8 | Word($1) }
    }

    mutating func append(littleEndian word: some FixedWidthInteger) {
        Swift.withUnsafeBytes(of: word.littleEndian) { append(contentsOf: $0) }
    }
}
