import Foundation

// The file sync service's stats, v2 and v1 (packages/modules/adb, docs/dev/sync.md). Its SEND and RECV move whole files
// in order, and an unfinished SEND deletes the file, so they don't fit the port's chunks at any offset.
struct ADBSync: Sendable {
    struct Stat: Equatable, Sendable {
        var mode: UInt32
        var size: UInt64
    }

    enum Failure: Error, Equatable {
        // Linux's number.
        case system(UInt32)
    }

    let stream: ADBStream
    let hasVersion2: Bool

    // Version 1 describes a link itself, and says neither why it can't nor more than 32 bits of the size.
    func stat(_ path: String, followsLinks: Bool) async throws -> Stat {
        let id = hasVersion2 ? (followsLinks ? "STA2" : "LST2") : "STAT"
        var request = Data(id.utf8)
        request.append(littleEndian: UInt32(path.utf8.count))
        request.append(Data(path.utf8))
        try await stream.write(request)
        return try Self.stat(from: try await stream.read(exactly: hasVersion2 ? 72 : 16), as: id)
    }

    // `reply` has the whole length its version gives it.
    static func stat(from reply: Data, as id: String) throws -> Stat {
        guard reply.prefix(4) == Data(id.utf8) else { throw ADBProtocolError("a file's status out of order") }
        guard id != "STAT" else {
            let mode = reply.littleEndian(UInt32.self, at: 4)
            guard mode != 0 else { throw Failure.system(UInt32(ENOENT)) }
            return Stat(mode: mode, size: UInt64(reply.littleEndian(UInt32.self, at: 8)))
        }
        let error = reply.littleEndian(UInt32.self, at: 4)
        guard error == 0 else { throw Failure.system(error) }
        return Stat(mode: reply.littleEndian(UInt32.self, at: 24), size: reply.littleEndian(UInt64.self, at: 40))
    }
}
