import Foundation

// Big-endian. The writer refuses what the reader would refuse, since a guest's text and pictures pass through both.
struct MessageWriter {
    private(set) var data: Data

    init(_ type: UInt8, capacity: Int = 32) {
        data = Data(capacity: capacity)
        data.append(type)
    }

    mutating func put(_ value: some FixedWidthInteger) {
        withUnsafeBytes(of: value.bigEndian) { data.append(contentsOf: $0) }
    }

    mutating func put(_ flag: Bool) { put(UInt8(flag ? 1 : 0)) }

    mutating func put(_ bytes: some Collection<UInt8>, upTo limit: Int) throws(ScreenWire.Problem) {
        guard bytes.count <= limit else { throw .malformed }
        data.append(contentsOf: bytes)
    }
}

struct MessageReader {
    private let data: Data
    private var at: Data.Index

    init(_ data: Data, upTo limit: Int) throws(ScreenWire.Problem) {
        guard data.count <= limit else { throw .malformed }
        self.data = data
        at = data.startIndex
    }

    mutating func get<Value: FixedWidthInteger>(_: Value.Type = Value.self) throws(ScreenWire.Problem) -> Value {
        let size = MemoryLayout<Value>.size
        guard data.endIndex - at >= size else { throw .malformed }
        var value: Value = 0
        for byte in data[at..<at + size] { value = (value << 8) | Value(truncatingIfNeeded: byte) }
        at += size
        return value
    }

    // Later versions may give the other bits a meaning.
    mutating func flag() throws(ScreenWire.Problem) -> Bool { try get(UInt8.self) & 1 != 0 }

    mutating func bytes(_ count: Int) throws(ScreenWire.Problem) -> Data {
        guard data.endIndex - at >= count else { throw .malformed }
        defer { at += count }
        return data.subdata(in: at..<at + count)
    }

    mutating func rest(upTo limit: Int) throws(ScreenWire.Problem) -> Data {
        guard data.endIndex - at <= limit else { throw .malformed }
        return try bytes(data.endIndex - at)
    }

    mutating func text(_ count: Int) throws(ScreenWire.Problem) -> String { try Self.text(bytes(count)) }

    mutating func restText(upTo limit: Int) throws(ScreenWire.Problem) -> String { try Self.text(rest(upTo: limit)) }

    // Foundation's initializer may drop a byte order mark, and a clipboard comes back as it was.
    private static func text(_ bytes: Data) throws(ScreenWire.Problem) -> String {
        guard let text = String(validating: bytes, as: UTF8.self) else { throw .malformed }
        return text
    }
}
