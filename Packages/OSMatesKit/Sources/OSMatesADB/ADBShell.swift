import Foundation

// The shell protocol, v2 (packages/modules/adb, shell_protocol.h): a byte of id and four of length before each part.
struct ADBShellReader: Sendable {
    enum Event: Equatable, Sendable {
        case output(Data)
        case error(Data)
        // The exit code, or 128 and the signal that ended the program.
        case exit(UInt8)
    }

    private enum Part: UInt8 {
        case output = 1
        case error = 2
        case exit = 3
    }

    private var header = Data()
    private var current: (part: Part, left: Int)?

    // A part is passed on as it comes, so its length needs no room.
    mutating func read(_ data: Data) throws(ADBProtocolError) -> [Event] {
        var events: [Event] = []
        var rest = data[...]
        while !rest.isEmpty {
            guard let (part, left) = current else {
                let taken = rest.prefix(5 - header.count)
                header.append(taken)
                rest = rest.dropFirst(taken.count)
                guard header.count == 5 else { break }
                let length = header.littleEndian(UInt32.self, at: 1)
                guard let part = Part(rawValue: header[header.startIndex]), part != .exit || length == 1 else {
                    throw ADBProtocolError("a part of a program's output that isn't the shell protocol's")
                }
                header = Data()
                current = length == 0 ? nil : (part, Int(length))
                continue
            }
            let bytes = Data(rest.prefix(left))
            rest = rest.dropFirst(bytes.count)
            current = bytes.count == left ? nil : (part, left - bytes.count)
            switch part {
            case .output: events.append(.output(bytes))
            case .error: events.append(.error(bytes))
            case .exit: events.append(.exit(bytes[bytes.startIndex]))
            }
        }
        return events
    }

    static let closeInput = Data([4, 0, 0, 0, 0])

    static func input(_ data: Data) -> Data {
        var packet = Data([0])
        packet.append(littleEndian: UInt32(data.count))
        packet.append(data)
        return packet
    }

    // One word for sh, whatever it holds.
    static func quoted(_ word: String) -> String {
        "'" + word.replacing("'", with: "'\\''") + "'"
    }
}
