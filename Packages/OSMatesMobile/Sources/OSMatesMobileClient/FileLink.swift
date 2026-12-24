import Foundation
import OSMatesMobileApplication
import OSMatesMobileDomain
import OSMatesRemoteAPI
import OSMatesRemoteProtocol
import OpenAPIRuntime

// The files of a machine.
extension RemoteMacLink {
    public func files(
        in place: MachinePlace, of machineID: String, after cursor: String?
    ) async throws(MacFailure) -> MachineFilePage {
        let page = try await call {
            try await client.listFiles(
                path: .init(machineId: machineID),
                query: .init(
                    folder: Schemas.FolderKind(place.folder), path: place.names.isEmpty ? nil : place.path,
                    limit: Self.pageLimit, cursor: cursor)
            ).ok.body.json
        }
        return MachineFilePage(page.items.map(MachineFile.init), next: page.nextCursor)
    }

    public func upload(
        _ file: URL, named name: String, to place: MachinePlace, of machineID: String, key: OrderKey,
        progress: @escaping @Sendable (TransferProgress) -> Void
    ) async throws(TransferFailure) -> MachineFile {
        guard let size = file.byteCount else { throw .fileUnavailable }
        let chunks = FileChunks(file: file) { progress(TransferProgress(bytes: $0, total: size)) }
        do {
            return MachineFile(
                try await call {
                    try await client.uploadFile(
                        path: .init(machineId: machineID),
                        query: .init(
                            folder: Schemas.FolderKind(place.folder), path: place.names.isEmpty ? nil : place.path,
                            name: name),
                        headers: .init(idempotencyKey: key.field),
                        body: .binary(HTTPBody(chunks, length: .known(size), iterationBehavior: .multiple))
                    ).created.body.json
                })
        } catch {
            throw .mac(error)
        }
    }

    public func download(
        _ place: MachinePlace, of machineID: String, to file: URL, continuing tag: String?,
        progress: @escaping @Sendable (TransferProgress) -> Void
    ) async throws(TransferFailure) {
        let writer = try FileWriter(file)
        let kept = tag == nil ? 0 : writer.size
        do {
            try await call {
                let answer = try await client.downloadFile(
                    path: .init(machineId: machineID),
                    query: .init(folder: Schemas.FolderKind(place.folder), path: place.path),
                    headers: .init(
                        range: kept > 0 ? "bytes=\(kept)-" : nil, ifRange: kept > 0 ? tag : nil))
                let body: HTTPBody
                let version: String
                switch answer {
                case .partialContent(let part) where part.headers.contentRange.hasPrefix("bytes \(kept)-"):
                    (body, version) = (try part.body.binary, part.headers.eTag)
                default:
                    let whole = try answer.ok
                    (body, version) = (try whole.body.binary, whole.headers.eTag)
                    try writer.empty()
                }
                let total: Int64? = if case .known(let length) = body.length { writer.size + length } else { nil }
                progress(TransferProgress(bytes: writer.size, total: total, tag: version))
                for try await chunk in body {
                    try writer.write(chunk)
                    progress(TransferProgress(bytes: writer.size, total: total, tag: version))
                }
                guard total == nil || writer.size == total else { throw MacFailure.unreachable }
            }
        } catch {
            throw writer.failure ?? .mac(error)
        }
    }
}

extension Schemas.FolderKind {
    init(_ folder: HomeFolder) {
        self.init(
            { () -> Value1Payload in
                switch folder {
                case .downloads: .downloads
                case .desktop: .desktop
                case .documents: .documents
                case .home: .home
                }
            }())
    }
}

extension MachineFile {
    init(_ file: Schemas.File) {
        let kind: Kind =
            switch file.kind.known {
            case .file: .file
            case .folder: .folder
            case .link: .link
            default: .other(file.kind.text)
            }
        self.init(name: file.name, kind: kind, sizeBytes: file.sizeBytes, modifiedAt: file.modifiedAt)
    }
}

extension URL {
    fileprivate var byteCount: Int64? {
        (try? FileManager.default.attributesOfItem(atPath: path(percentEncoded: false))[.size] as? Int64)
    }
}

// A file as the network takes it, from its start each time it is read.
private struct FileChunks: AsyncSequence, Sendable {
    typealias Element = ArraySlice<UInt8>

    static let length = 128 << 10

    var file: URL
    var progress: @Sendable (Int64) -> Void

    func makeAsyncIterator() -> Iterator {
        Iterator(handle: try? FileHandle(forReadingFrom: file), progress: progress)
    }

    struct Iterator: AsyncIteratorProtocol {
        var handle: FileHandle?
        var progress: @Sendable (Int64) -> Void
        var offset: Int64 = 0

        mutating func next() async throws -> ArraySlice<UInt8>? {
            guard let handle else { throw CocoaError(.fileReadUnknown) }
            // What was asked for before is on its way by now.
            progress(offset)
            guard let data = try handle.read(upToCount: FileChunks.length), !data.isEmpty else { return nil }
            offset += Int64(data.count)
            return ArraySlice(data)
        }
    }
}

// Its own errors stand beside the network's, which would hide them.
private final class FileWriter: @unchecked Sendable {
    private let handle: FileHandle
    private(set) var size: Int64
    private(set) var failure: TransferFailure?

    init(_ file: URL) throws(TransferFailure) {
        do {
            if file.byteCount == nil { try Data().write(to: file) }
            handle = try FileHandle(forWritingTo: file)
            size = Int64(try handle.seekToEnd())
        } catch {
            throw Self.failure(for: error)
        }
    }

    func empty() throws {
        try noting {
            try handle.truncate(atOffset: 0)
            size = 0
        }
    }

    func write(_ bytes: ArraySlice<UInt8>) throws {
        try noting {
            try handle.write(contentsOf: bytes)
            size += Int64(bytes.count)
        }
    }

    private func noting(_ body: () throws -> Void) throws {
        do {
            try body()
        } catch {
            failure = Self.failure(for: error)
            throw error
        }
    }

    private static func failure(for error: any Error) -> TransferFailure {
        let code = (error as NSError).userInfo[NSUnderlyingErrorKey] as? POSIXError
        return (error as? CocoaError)?.code == .fileWriteOutOfSpace || code?.code == .ENOSPC
            ? .noSpace : .fileUnavailable
    }
}
