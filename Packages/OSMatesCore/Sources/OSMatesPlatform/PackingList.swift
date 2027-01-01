import Darwin
import Foundation

// What bsdtar packs for a guest, as an mtree(5) specification, which bsdtar reads as an archive and takes each entry's
// bytes, size, mode and time from the item it names. A hard link is a file of its own there, which every guest takes,
// where bsdtar's own walk writes the second name as a link to the first (ADR-0045 point 5). No name reaches bsdtar as
// an option or a pattern.
struct PackingList {
    private(set) var text = Array("#mtree\n".utf8)

    private let folder: String
    private let keepsLinks: Bool

    init(folder: String, keepsLinks: Bool) {
        self.folder = folder
        self.keepsLinks = keepsLinks
    }

    // The item under `folder` by its own name, with what it holds, through no link.
    mutating func add(_ item: String) throws {
        let item = item.count > 1 && item.hasSuffix("/") ? String(item.dropLast()) : item
        guard let root = strdup(item) else { throw HostFileError.unreadable(item, HostFiles.reason(errno)) }
        defer { free(root) }
        var arguments: [UnsafeMutablePointer<CChar>?] = [root, nil]
        guard let stream = fts_open(&arguments, FTS_PHYSICAL | FTS_NOCHDIR, nil) else {
            throw HostFileError.unreadable(item, HostFiles.reason(errno))
        }
        defer { fts_close(stream) }
        let parent = item.utf8.count - (item.utf8.split(separator: UInt8(ascii: "/")).last?.count ?? 0)
        while true {
            errno = 0
            guard let entry = fts_read(stream) else {
                guard errno == 0 else { throw HostFileError.unreadable(item, HostFiles.reason(errno)) }
                return
            }
            guard let name = entry.pointee.fts_path else { continue }
            let path = UnsafeRawBufferPointer(start: name, count: strlen(name))
            switch Int32(entry.pointee.fts_info) {
            case FTS_D:
                add(path, below: parent, " type=dir")
            case FTS_F:
                add(path, below: parent, " type=file nlink=1")
            case FTS_SL, FTS_SLNONE:
                guard keepsLinks else { continue }
                add(path, below: parent, " type=link link=", target: try Self.target(of: name))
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

    private mutating func add(
        _ path: UnsafeRawBufferPointer, below parent: Int, _ keywords: String, target: [UInt8] = []
    ) {
        escape(folder.utf8)
        text.append(UInt8(ascii: "/"))
        escape(path.dropFirst(parent))
        text += keywords.utf8
        escape(target)
        text += " contents=".utf8
        escape(path)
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
