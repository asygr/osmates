import Darwin
import Foundation

// Writes on permanent storage when they return, which a Mac that loses power still has (ADR-0064, ADR-0093).
enum DurableFile {
    typealias Flush = @Sendable (Int32) -> Int32
    static let flush: Flush = { fcntl($0, F_FULLFSYNC) }

    static func create(_ data: Data, at file: URL, flush: Flush = flush) throws {
        let descriptor = open(file.path, O_CREAT | O_EXCL | O_WRONLY | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw StorageError.writeFailed(file.path, String(cString: strerror(errno))) }
        defer { close(descriptor) }
        let written = data.withUnsafeBytes { Darwin.write(descriptor, $0.baseAddress, $0.count) }
        guard written == data.count, flush(descriptor) != -1 else {
            throw StorageError.writeFailed(file.path, String(cString: strerror(errno)))
        }
    }

    // Through a file beside it and a rename, so that a reader finds the old data or the new. A TPM state file's is
    // `<name>.new`, which the TPM removes as a save a crash cut short (ADR-0051 point 4).
    static func replace(_ file: URL, with data: Data, through staged: URL? = nil, flush: Flush = flush) throws {
        let staged =
            staged ?? file.deletingLastPathComponent().appending(path: ".\(file.lastPathComponent).writing")
        unlink(staged.path)
        do {
            try create(data, at: staged, flush: flush)
            guard rename(staged.path, file.path) == 0 else {
                throw StorageError.writeFailed(file.path, String(cString: strerror(errno)))
            }
        } catch StorageError.writeFailed(_, let reason) {
            unlink(staged.path)
            throw StorageError.writeFailed(file.path, reason)
        }
        try synchronize(file.deletingLastPathComponent(), flush: flush)
    }

    // Whole as `replace` writes it, and only where no file is: false when one is there already.
    static func createWhole(_ data: Data, at file: URL, flush: Flush = flush) throws -> Bool {
        let staged = file.deletingLastPathComponent().appending(path: ".\(file.lastPathComponent).\(UUID()).writing")
        defer { unlink(staged.path) }
        try create(data, at: staged, flush: flush)
        guard renamex_np(staged.path, file.path, UInt32(RENAME_EXCL)) == 0 else {
            if errno == EEXIST { return false }
            throw StorageError.writeFailed(file.path, String(cString: strerror(errno)))
        }
        try synchronize(file.deletingLastPathComponent(), flush: flush)
        return true
    }

    // A folder's entries, or a file that others wrote.
    static func synchronize(_ url: URL, flush: Flush = flush) throws {
        let descriptor = open(url.path, O_RDONLY | O_CLOEXEC)
        guard descriptor >= 0 else { throw StorageError.writeFailed(url.path, String(cString: strerror(errno))) }
        defer { close(descriptor) }
        guard flush(descriptor) != -1 else {
            throw StorageError.writeFailed(url.path, String(cString: strerror(errno)))
        }
    }
}
