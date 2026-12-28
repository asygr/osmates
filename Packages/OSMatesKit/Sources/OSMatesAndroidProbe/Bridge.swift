import Darwin
import Foundation

enum ProbeError: Error, CustomStringConvertible {
    case usage(String)
    case bridge(String)

    var description: String {
        switch self {
        case .usage(let text), .bridge(let text): text
        }
    }
}

// A client of adbd's protocol (packages/modules/adb, docs/dev/protocol.md) over one connection, a service at a time.
// Its calls block.
final class Bridge {
    private enum Command: UInt32 {
        case connect = 0x4E58_4E43
        case authenticate = 0x4854_5541
        case open = 0x4E45_504F
        case okay = 0x5941_4B4F
        case close = 0x4553_4C43
        case write = 0x4554_5257
        case startTLS = 0x534C_5453
    }

    private struct Message {
        var command: Command?
        var first: UInt32
        var second: UInt32
        var payload: Data
    }

    private static let version: UInt32 = 0x0100_0001
    private static let largestPayload: UInt32 = 256 << 10

    private let handle: FileHandle
    private var nextStream: UInt32 = 1
    private(set) var banner = ""

    init(_ handle: FileHandle) throws {
        self.handle = handle
        var limit = timeval(tv_sec: 120, tv_usec: 0)
        setsockopt(handle.fileDescriptor, SOL_SOCKET, SO_RCVTIMEO, &limit, socklen_t(MemoryLayout<timeval>.size))
        try handle.write(contentsOf: Self.greeting)
        let answer = try receive()
        switch answer.command {
        case .connect: banner = String(decoding: answer.payload, as: UTF8.self)
        case .authenticate: throw ProbeError.bridge("adbd asks for a key")
        case .startTLS: throw ProbeError.bridge("adbd asks for TLS")
        default: throw ProbeError.bridge("adbd answered \(answer)")
        }
    }

    // Everything the service writes until it ends, after `input` went to it.
    func run(_ service: String, input: FileHandle? = nil) throws -> Data {
        let stream = nextStream
        nextStream += 1
        try send(.open, stream, 0, Data(service.utf8) + [0])
        var peer: UInt32 = 0
        var output = Data()
        var left = input
        while true {
            let message = try receive()
            guard message.second == stream else { continue }
            switch message.command {
            case .okay:
                peer = message.first
                if let source = left {
                    let piece = try source.read(upToCount: Int(Self.largestPayload)) ?? Data()
                    if piece.isEmpty { left = nil } else { try send(.write, stream, peer, piece) }
                }
            case .write:
                output += message.payload
                try send(.okay, stream, message.first)
            case .close:
                if peer == 0 { throw ProbeError.bridge("adbd refused \(service)") }
                try send(.close, stream, message.first)
                return output
            default:
                throw ProbeError.bridge("adbd answered \(message) to \(service)")
            }
        }
    }

    // What a service answers first to `request`.
    func exchange(_ service: String, _ request: Data) throws -> Data {
        let stream = nextStream
        nextStream += 1
        try send(.open, stream, 0, Data(service.utf8) + [0])
        guard case let opened = try receive(), opened.command == .okay else {
            throw ProbeError.bridge("adbd refused \(service)")
        }
        try send(.write, stream, opened.first, request)
        while true {
            let message = try receive()
            switch message.command {
            case .okay: continue
            case .write: return message.payload
            default: throw ProbeError.bridge("\(service) ended without an answer")
            }
        }
    }

    // How a client of adbd starts.
    static let greeting = packet(.connect, version, largestPayload, Data("host::features=cmd".utf8))

    private static func packet(_ command: Command, _ first: UInt32, _ second: UInt32, _ payload: Data) -> Data {
        let sum = payload.reduce(UInt32(0)) { $0 &+ UInt32($1) }
        let words = [command.rawValue, first, second, UInt32(payload.count), sum, ~command.rawValue]
        return Data(words.flatMap { word in withUnsafeBytes(of: word.littleEndian, Array.init) }) + payload
    }

    private func send(_ command: Command, _ first: UInt32, _ second: UInt32, _ payload: Data = Data()) throws {
        try handle.write(contentsOf: Self.packet(command, first, second, payload))
    }

    private func receive() throws -> Message {
        let header = try read(24)
        let words = header.withUnsafeBytes { bytes in
            (0..<6).map { UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: $0 * 4, as: UInt32.self)) }
        }
        guard words[3] <= 1 << 20 else { throw ProbeError.bridge("adbd sent a message of \(words[3]) bytes") }
        return Message(
            command: Command(rawValue: words[0]), first: words[1], second: words[2], payload: try read(Int(words[3])))
    }

    private func read(_ count: Int) throws -> Data {
        var bytes = [UInt8](repeating: 0, count: count)
        var done = 0
        while done < count {
            let result = bytes.withUnsafeMutableBytes {
                Darwin.read(handle.fileDescriptor, $0.baseAddress?.advanced(by: done), count - done)
            }
            if result < 0, errno == EINTR { continue }
            guard result > 0 else {
                throw ProbeError.bridge(result == 0 ? "adbd hung up" : String(cString: strerror(errno)))
            }
            done += result
        }
        return Data(bytes)
    }
}
