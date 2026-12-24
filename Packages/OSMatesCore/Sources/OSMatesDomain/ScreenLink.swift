import Foundation

// Which protocol a device's view speaks: a paired Mac's and the browser's (ADR-0174), or the screen's socket of the
// remote API (docs/remote-protocol.md section 5.1).
public enum RemoteViewKind: String, Codable, Hashable, Sendable, CaseIterable {
    case view, screen
}

// What osmates-remoted, which has the viewer's WebSocket, and a machine's worker, which has its screen, say on the
// socket between them. The viewer's and the worker's messages go through as they are; the rest is what only the process
// with the WebSocket knows. Each is a byte of type, the length of what follows in 4 bytes, and that (ADR-0267).
public enum ScreenLink: Hashable, Sendable {
    // To the worker: the WebSocket is up; before it the worker says nothing.
    case opened
    // A viewer's message, and when it came, in ns of CLOCK_MONOTONIC_RAW, which every process of this Mac reads alike.
    case received(Data, at: UInt64)
    // A ping's way to the viewer and back, in ns.
    case roundTrip(UInt64)

    // To osmates-remoted: a message for the viewer.
    case send(Data)
    // The worker read a viewer's message of so many bytes.
    case read(UInt32)
    // The code of the WebSocket's close.
    case end(UInt16)

    public struct Malformed: Error, Hashable, Sendable {
        public init() {}
    }

    // A screen's largest message, 8 MiB, with what is put before it.
    public static let maximumPayload = (8 << 20) + 8

    public var encoded: Data {
        switch self {
        case .opened: Self.frame(0x01, 0) { _ in }
        case .received(let message, let nanoseconds):
            Self.frame(0x02, 8 + message.count) { out in
                Self.put(nanoseconds, into: &out)
                out.append(message)
            }
        case .roundTrip(let nanoseconds): Self.frame(0x03, 8) { Self.put(nanoseconds, into: &$0) }
        case .send(let message): Self.frame(0x41, message.count) { $0.append(message) }
        case .read(let bytes): Self.frame(0x42, 4) { Self.put(bytes, into: &$0) }
        case .end(let code): Self.frame(0x43, 2) { Self.put(code, into: &$0) }
        }
    }

    // One whole message, as `ViewChannel` gives it.
    public static func decode(_ data: Data) throws(Malformed) -> ScreenLink {
        guard data.count >= ViewMessage.headerSize, let type = data.first else { throw Malformed() }
        let rest = data.dropFirst(ViewMessage.headerSize)
        switch type {
        case 0x01 where rest.isEmpty: return .opened
        case 0x02 where rest.count >= 8: return .received(Data(rest.dropFirst(8)), at: number(rest.prefix(8)))
        case 0x03 where rest.count == 8: return .roundTrip(number(rest))
        case 0x41: return .send(Data(rest))
        case 0x42 where rest.count == 4: return .read(number(rest))
        case 0x43 where rest.count == 2: return .end(number(rest))
        default: throw Malformed()
        }
    }

    private static func frame(_ type: UInt8, _ count: Int, _ body: (inout Data) -> Void) -> Data {
        var out = Data(capacity: ViewMessage.headerSize + count)
        out.append(type)
        put(UInt32(count), into: &out)
        body(&out)
        return out
    }

    private static func put<Number: FixedWidthInteger>(_ value: Number, into out: inout Data) {
        withUnsafeBytes(of: value.bigEndian) { out.append(contentsOf: $0) }
    }

    private static func number<Number: FixedWidthInteger>(_ bytes: Data) -> Number {
        bytes.reduce(0) { $0 << 8 | Number($1) }
    }
}
