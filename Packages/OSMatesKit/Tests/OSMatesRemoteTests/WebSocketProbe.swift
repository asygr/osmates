import Foundation
import OSMatesTesting

// A WebSocket client's side as RFC 6455 has it, on a plain TCP connection: the upgrade's head, then frames.
final class WebSocketProbe {
    private let peer: LoopbackPeer
    private var buffer = Data()

    init(port: Int) async throws {
        peer = try await LoopbackPeer.connected(to: port)
    }

    func send(_ bytes: Data) async throws {
        try await peer.write(bytes)
    }

    private func fill(_ count: Int) async throws {
        while buffer.count < count {
            let read = try await peer.read(upTo: 4096)
            guard !read.isEmpty else { throw POSIXError(.ECONNRESET) }
            buffer.append(read)
        }
    }

    // The answer's head, up to its empty line.
    func head() async throws -> String {
        let end = Data("\r\n\r\n".utf8)
        while buffer.range(of: end) == nil {
            try await fill(buffer.count + 1)
        }
        guard let range = buffer.range(of: end) else { throw POSIXError(.EBADMSG) }
        let head = String(decoding: buffer[..<range.lowerBound], as: UTF8.self)
        buffer = Data(buffer[range.upperBound...])
        return head
    }

    // One unmasked frame from the server, of at most 125 bytes or a 16-bit length.
    func frame() async throws -> (opcode: UInt8, payload: Data) {
        try await fill(2)
        let opcode = buffer[buffer.startIndex] & 0x0F
        var length = Int(buffer[buffer.startIndex + 1] & 0x7F)
        var start = 2
        if length == 126 {
            try await fill(4)
            length = Int(buffer[buffer.startIndex + 2]) << 8 | Int(buffer[buffer.startIndex + 3])
            start = 4
        }
        try await fill(start + length)
        let payload = Data(buffer[(buffer.startIndex + start)..<(buffer.startIndex + start + length)])
        buffer = Data(buffer.dropFirst(start + length))
        return (opcode, payload)
    }

    // A client's frame, masked as RFC 6455 5.3 requires; at most 125 bytes.
    static func masked(opcode: UInt8, _ payload: Data) -> Data {
        let mask: [UInt8] = [0x37, 0xFA, 0x21, 0x3D]
        var frame = Data([0x80 | opcode, 0x80 | UInt8(payload.count)])
        frame.append(contentsOf: mask)
        frame.append(contentsOf: payload.enumerated().map { $0.element ^ mask[$0.offset % 4] })
        return frame
    }
}
