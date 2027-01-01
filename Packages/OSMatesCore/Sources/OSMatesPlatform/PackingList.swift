import Darwin
import Foundation

// What bsdtar packs for a guest, as an mtree(5) specification, which bsdtar reads as an archive and takes each entry's
// bytes, size, mode and time from the item it names. A hard link is a file of its own there, which every guest takes,
// where bsdtar's own walk writes the second name as a link to the first (ADR-0045 point 5). No name reaches bsdtar as
// an option or a pattern.
struct PackingList {
    private(set) var text = Array("#mtree\n".utf8)

    private let keepsLinks: Bool

    init(keepsLinks: Bool) {
        self.keepsLinks = keepsLinks
    }

    // The item under `folder` by its own name, with what it holds, through no link.
    mutating func add(_ item: String, under folder: String) throws {
        let item = item.count > 1 && item.hasSuffix("/") ? String(item.dropLast()) : item
        let name = item.utf8.split(separator: UInt8(ascii: "/")).last.map(Array.init) ?? []
        try add(item, as: Array((folder + "/").utf8) + name, readFrom: item)
    }

    // The item as `name`, its bytes read at `place`, which names it from the folder bsdtar starts in.
    mutating func add(_ item: String, as name: [UInt8], readFrom place: String) throws {
        guard let root = strdup(item) else { throw HostFileError.unreadable(item, HostFiles.reason(errno)) }
        defer { free(root) }
        var arguments: [UnsafeMutablePointer<CChar>?] = [root, nil]
        guard let stream = fts_open(&arguments, FTS_PHYSICAL | FTS_NOCHDIR, nil) else {
            throw HostFileError.unreadable(item, HostFiles.reason(errno))
        }
        defer { fts_close(stream) }
        let place = Array(place.utf8)
        while true {
            errno = 0
            guard let entry = fts_read(stream) else {
                guard errno == 0 else { throw HostFileError.unreadable(item, HostFiles.reason(errno)) }
                return
            }
            guard let start = entry.pointee.fts_path else { continue }
            let path = UnsafeRawBufferPointer(start: start, count: strlen(start))
            let below = path.dropFirst(item.utf8.count)
            switch Int32(entry.pointee.fts_info) {
            case FTS_D:
                add(name + below, " type=dir", from: place + below)
            case FTS_F:
                add(name + below, " type=file nlink=1", from: place + below)
            case FTS_SL, FTS_SLNONE:
                guard keepsLinks else { continue }
                add(name + below, " type=link link=", target: try Self.target(of: start), from: place + below)
            case FTS_DP:
                continue
            case FTS_DEFAULT:
                // No archive holds a socket, and bsdtar passes over one.
                if entry.pointee.fts_statp.pointee.st_mode & S_IFMT == S_IFSOCK { continue }
                throw HostFileError.notPlain(String(decoding: path, as: UTF8.self))
            default:
                throw HostFileError.unreadable(
                    String(decoding: path, as: UTF8.self), HostFiles.reason(entry.pointee.fts_errno))
            }
        }
    }

    private mutating func add(_ name: [UInt8], _ keywords: String, target: [UInt8] = [], from place: [UInt8]) {
        escape(name)
        text += keywords.utf8
        escape(target)
        text += " contents=".utf8
        escape(place)
        text.append(UInt8(ascii: "\n"))
    }

    private static func target(of link: UnsafePointer<CChar>) throws -> [UInt8] {
        var target = [CChar](repeating: 0, count: Int(PATH_MAX))
        let length = readlink(link, &target, target.count)
        guard length >= 0 else { throw HostFileError.unreadable(String(cString: link), HostFiles.reason(errno)) }
        return target.prefix(length).map(UInt8.init(bitPattern:))
    }

    // mtree(5) takes any byte as a backslash and three octal digits.
    private mutating func escape(_ bytes: some Sequence<UInt8>) {
        for byte in bytes {
            switch byte {
            case UInt8(ascii: "a")...UInt8(ascii: "z"), UInt8(ascii: "A")...UInt8(ascii: "Z"),
                UInt8(ascii: "0")...UInt8(ascii: "9"), UInt8(ascii: "/"), UInt8(ascii: "."), UInt8(ascii: "-"),
                UInt8(ascii: "_"):
                text.append(byte)
            default:
                let zero = UInt8(ascii: "0")
                text += [UInt8(ascii: "\\"), zero + (byte >> 6), zero + (byte >> 3 & 7), zero + (byte & 7)]
            }
        }
    }
}
