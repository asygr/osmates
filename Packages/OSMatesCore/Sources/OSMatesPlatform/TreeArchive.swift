import Darwin
import Foundation
import OSMatesApplication
import Synchronization

// Files and folders as a tar stream, ustar with pax records where ustar has no room. A hard link is a file of its own
// there, which every guest takes, where bsdtar writes the second name as a link to the first. Each item is opened once,
// through no link, and described by what was opened: a link put in its place while the archive is read is a link or a
// refusal, never what it leads to (ADR-0045 point 5).
final class TreeArchive: HostByteSource {
    struct Item: Sendable {
        let folder: FolderDescriptor
        // Below the folder.
        let path: [UInt8]
        let name: [UInt8]
    }

    private let reader: Mutex<Reader>
    private let io = BlockingIO()
    private let hasher = SHA256Stream()

    init(_ items: [Item], keepsLinks: Bool) {
        reader = Mutex(Reader(waiting: items.reversed(), keepsLinks: keepsLinks))
    }

    func read(upTo count: Int) async throws -> Data? {
        let data = try await io.run { [self] in try reader.withLock { try $0.read(upTo: count) } }
        if let data { hasher.update(data) }
        return data
    }

    func finish() async throws -> String {
        reader.withLock { $0.stop() }
        return hasher.hex
    }

    func cancel() async {
        reader.withLock { $0.stop() }
    }

    private struct Reader {
        // The next one last.
        var waiting: [Item]
        let keepsLinks: Bool
        private var ready = Data()
        private var file: (handle: FileHandle, left: UInt64, padding: Int, name: String)?
        private var isEnded = false

        init(waiting: [Item], keepsLinks: Bool) {
            self.waiting = waiting
            self.keepsLinks = keepsLinks
        }

        mutating func stop() {
            waiting = []
            file = nil
            ready = Data()
            isEnded = true
        }

        // All of `count` until the end, as each read goes to the guest as a message of its own.
        mutating func read(upTo count: Int) throws -> Data? {
            var data = Data()
            while data.count < count, let next = try part(upTo: count - data.count) {
                data += next
            }
            return data.isEmpty ? nil : data
        }

        private mutating func part(upTo count: Int) throws -> Data? {
            while true {
                if !ready.isEmpty {
                    defer { ready = Data(ready.dropFirst(count)) }
                    return ready.prefix(count)
                }
                if let (handle, left, padding, name) = file {
                    guard left > 0 else {
                        file = nil
                        ready = Data(count: padding)
                        continue
                    }
                    let data = try handle.read(upToCount: Int(min(UInt64(count), left))) ?? Data()
                    guard !data.isEmpty else {
                        throw HostFileError.unreadable(name, "it got shorter while it was copied")
                    }
                    file?.left -= UInt64(data.count)
                    return data
                }
                if let item = waiting.popLast() {
                    try open(item)
                } else if !isEnded {
                    isEnded = true
                    ready = Data(count: 2 * TarHeader.block)
                } else {
                    return nil
                }
            }
        }

        private mutating func open(_ item: Item) throws {
            let shown = String(decoding: item.path, as: UTF8.self)
            let descriptor = (item.path.map(CChar.init(bitPattern:)) + [0]).withUnsafeBufferPointer {
                openat(
                    item.folder.descriptor, $0.baseAddress!,
                    O_RDONLY | O_SYMLINK | O_NOFOLLOW_ANY | O_NONBLOCK | O_CLOEXEC)
            }
            // A socket, which no archive holds and bsdtar passes over too.
            if descriptor < 0, errno == EOPNOTSUPP { return }
            guard descriptor >= 0 else { throw HostFileError.unreadable(shown, HostFiles.reason(errno)) }
            let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
            var status = stat()
            guard fstat(descriptor, &status) == 0 else {
                throw HostFileError.unreadable(shown, HostFiles.reason(errno))
            }
            switch status.st_mode & S_IFMT {
            case S_IFDIR:
                ready = TarHeader(.folder, name: item.name + [UInt8(ascii: "/")], status).data
                for name in try Self.names(in: descriptor, of: shown).reversed() {
                    waiting.append(
                        Item(
                            folder: item.folder, path: item.path + [UInt8(ascii: "/")] + name,
                            name: item.name + [UInt8(ascii: "/")] + name))
                }
            case S_IFREG:
                let size = UInt64(status.st_size)
                ready = TarHeader(.file, name: item.name, status, size: size).data
                file = (handle, size, TarHeader.padding(after: size), shown)
            case S_IFLNK:
                guard keepsLinks else { return }
                var target = [UInt8](repeating: 0, count: Int(PATH_MAX))
                let length = target.withUnsafeMutableBytes {
                    freadlink(descriptor, $0.baseAddress!.assumingMemoryBound(to: CChar.self), $0.count)
                }
                guard length >= 0 else { throw HostFileError.unreadable(shown, HostFiles.reason(errno)) }
                ready = TarHeader(.link, name: item.name, status, target: Array(target.prefix(length))).data
            default:
                throw HostFileError.notPlain(shown)
            }
        }

        // In the order of their bytes.
        private static func names(in descriptor: Int32, of path: String) throws -> [[UInt8]] {
            let copy = fcntl(descriptor, F_DUPFD_CLOEXEC, 0)
            guard copy >= 0, let folder = fdopendir(copy) else {
                let failure = errno
                if copy >= 0 { close(copy) }
                throw HostFileError.unreadable(path, HostFiles.reason(failure))
            }
            defer { closedir(folder) }
            var names: [[UInt8]] = []
            while true {
                errno = 0
                guard let entry = readdir(folder) else {
                    guard errno == 0 else { throw HostFileError.unreadable(path, HostFiles.reason(errno)) }
                    return names.sorted { $0.lexicographicallyPrecedes($1) }
                }
                let name = withUnsafeBytes(of: &entry.pointee.d_name) {
                    Array($0.prefix(Int(entry.pointee.d_namlen)))
                }
                if name != Array(".".utf8), name != Array("..".utf8) { names.append(name) }
            }
        }
    }
}

// An entry's header (POSIX.1-2024 pax), after a pax one for what ustar's fields cannot hold.
struct TarHeader {
    enum Kind: UInt8 {
        case file = 0x30
        case link = 0x32
        case folder = 0x35
        fileprivate static let records: UInt8 = 0x78
    }

    static let block = 512

    private(set) var data = Data()

    init(_ kind: Kind, name: [UInt8], _ status: stat, size: UInt64 = 0, target: [UInt8] = []) {
        var records: [UInt8] = []
        let place = Self.place(name)
        if place == nil { records += Self.record("path", name) }
        if !Self.fits(target) { records += Self.record("linkpath", target) }
        func number(_ key: String, _ value: UInt64, digits: Int) -> UInt64 {
            guard value >> (3 * digits) != 0 else { return value }
            records += Self.record(key, Array(String(value).utf8))
            return 0
        }
        let fields = (
            uid: number("uid", UInt64(status.st_uid), digits: 7), gid: number("gid", UInt64(status.st_gid), digits: 7),
            size: number("size", size, digits: 11),
            time: number("mtime", UInt64(max(0, status.st_mtimespec.tv_sec)), digits: 11)
        )
        if !records.isEmpty {
            data += Self.header(
                Kind.records, name: Array("PaxHeader".utf8), mode: 0o644, uid: 0, gid: 0, size: UInt64(records.count),
                time: fields.time)
            data += records + [UInt8](repeating: 0, count: Self.padding(after: UInt64(records.count)))
        }
        // What reads no pax record finds a name of the same end.
        let short = place ?? (folder: [], name: Array(Self.ascii(name).suffix(100)))
        data += Self.header(
            kind.rawValue, name: short.name, folder: short.folder, mode: UInt64(status.st_mode & 0o7777),
            uid: fields.uid, gid: fields.gid, size: fields.size, time: fields.time,
            target: Array(Self.ascii(target).prefix(100)))
    }

    static func padding(after size: UInt64) -> Int {
        (block - Int(size % UInt64(block))) % block
    }

    private static func fits(_ bytes: [UInt8]) -> Bool {
        bytes.count <= 100 && bytes.allSatisfy { $0 < 0x80 }
    }

    private static func ascii(_ bytes: [UInt8]) -> [UInt8] {
        bytes.map { $0 < 0x80 ? $0 : UInt8(ascii: "_") }
    }

    // ustar's prefix and name, which are read with a slash between them.
    private static func place(_ name: [UInt8]) -> (folder: [UInt8], name: [UInt8])? {
        if fits(name) { return ([], name) }
        guard name.allSatisfy({ $0 < 0x80 }),
            let slash = name.indices.dropLast().first(where: {
                $0 > 0 && name[$0] == UInt8(ascii: "/") && name.count - $0 - 1 <= 100
            }), slash <= 155
        else { return nil }
        return (Array(name[..<slash]), Array(name[(slash + 1)...]))
    }

    // A record's length counts its own digits.
    private static func record(_ key: String, _ value: [UInt8]) -> [UInt8] {
        let rest = Array(" \(key)=".utf8) + value + [UInt8(ascii: "\n")]
        var length = rest.count
        while length != rest.count + String(length).utf8.count {
            length = rest.count + String(length).utf8.count
        }
        return Array(String(length).utf8) + rest
    }

    private static func header(
        _ kind: UInt8, name: [UInt8], folder: [UInt8] = [], mode: UInt64, uid: UInt64, gid: UInt64, size: UInt64,
        time: UInt64, target: [UInt8] = []
    ) -> Data {
        var header = Data(count: block)
        func put(_ bytes: [UInt8], at place: Int) {
            header.replaceSubrange(place..<place + bytes.count, with: bytes)
        }
        func put(_ value: UInt64, digits: Int, at place: Int) {
            let text = Array(String(value, radix: 8).utf8)
            put([UInt8](repeating: 0x30, count: digits - text.count) + text, at: place)
        }
        put(name, at: 0)
        put(mode, digits: 7, at: 100)
        put(uid, digits: 7, at: 108)
        put(gid, digits: 7, at: 116)
        put(size, digits: 11, at: 124)
        put(time, digits: 11, at: 136)
        put(Array("        ".utf8), at: 148)
        put([kind], at: 156)
        put(target, at: 157)
        put(Array("ustar\0".utf8) + Array("00".utf8), at: 257)
        put(folder, at: 345)
        put(header.reduce(0) { $0 + UInt64($1) }, digits: 6, at: 148)
        put([0], at: 154)
        return header
    }
}
