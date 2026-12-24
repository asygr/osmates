import Foundation
import OSMatesApplication
import OSMatesDomain
import OSMatesRemoteAPI
import OSMatesRemoteProtocol
import OpenAPIRuntime

// What happens inside a machine: its files, its clipboard and its SSH port. osmatesd decides and asks the guest agent;
// this carries the bytes (ADR-0276).
extension RemoteOperations {
    private func transfer(_ call: DeviceFileCall) async throws -> DeviceFileReply {
        switch try await answer(.files(call, by: caller())) {
        case .files(let reply): return reply
        case .problem(let problem): throw ProblemError(problem)
        default: throw Self.otherReply
        }
    }

    private static func place(
        _ machine: String, _ folder: Components.Schemas.FolderKind, _ path: String?
    ) throws -> DeviceFileCall.Place {
        guard let folder = HomeFolder(rawValue: folder.text) else {
            throw ProblemError(400, .invalidRequest, "folder is downloads, desktop, documents or home.")
        }
        let path = path ?? ""
        guard HomePlace.isPath(path) else {
            throw ProblemError(400, .invalidRequest, "path is at most \(HomePlace.maximumPath) bytes.")
        }
        return .init(machine: machine, folder: folder, path: path)
    }

    // MARK: - Files

    func listFiles(_ input: Operations.ListFiles.Input) async throws -> Operations.ListFiles.Output {
        let query = input.query
        let place = try Self.place(input.path.machineId, query.folder, query.path)
        let limit = try Page<HomeFile>.length(query.limit)
        guard case .files(let files, let next) = try await read(.files(place, limit: limit, cursor: query.cursor))
        else { throw Self.otherReply }
        return .ok(.init(body: .json(.init(items: files.map { .init($0) }, nextCursor: next))))
    }

    func uploadFile(_ input: Operations.UploadFile.Input) async throws -> Operations.UploadFile.Output {
        guard case .binary(let body) = input.body, let run = RemoteCaller.run else { throw Self.unreadable }
        let query = input.query
        guard Self.isFileName(query.name) else {
            throw ProblemError(
                400, .invalidRequest, "name is 1 to 255 bytes without a slash, and not . or ...",
                errors: [.init(pointer: "/name", detail: "This can’t be a file’s name.")])
        }
        let place = try Self.place(input.path.machineId, query.folder, query.path)
        let size: UInt64? = if case .known(let length) = body.length { UInt64(clamping: length) } else { nil }
        guard
            case .upload(let id) = try await transfer(.openUpload(place, name: query.name, size: size, run: run))
        else { throw Self.otherReply }
        do {
            var offset: UInt64 = 0
            var pending = Data()
            let send = { (data: Data) in
                _ = try await transfer(.write(id, offset: offset, data: data))
                offset += UInt64(data.count)
            }
            for try await chunk in body.failing(after: Self.longestPause) {
                pending += chunk
                while pending.count >= HomeFileRequest.maximumChunk {
                    try await send(Data(pending.prefix(HomeFileRequest.maximumChunk)))
                    pending = Data(pending.dropFirst(HomeFileRequest.maximumChunk))
                }
            }
            if !pending.isEmpty { try await send(pending) }
            guard case .file(let file) = try await transfer(.finish(id)) else { throw Self.otherReply }
            return .created(.init(body: .json(.init(file))))
        } catch {
            _ = try? await transfer(.close(id))
            throw error
        }
    }

    static let longestPause = Duration.seconds(60)

    static func isFileName(_ name: String) -> Bool {
        (1...255).contains(name.utf8.count) && name != "." && name != ".."
            && !name.unicodeScalars.contains { $0 == "/" || $0.properties.generalCategory == .control }
    }

    func downloadFile(_ input: Operations.DownloadFile.Input) async throws -> Operations.DownloadFile.Output {
        guard let run = RemoteCaller.run else { throw ProblemError(.notAdmitted) }
        guard !input.query.path.isEmpty else { throw Self.unreadable }
        let place = try Self.place(input.path.machineId, input.query.folder, input.query.path)
        guard case .download(let file) = try await transfer(.openDownload(place, run: run)) else {
            throw Self.otherReply
        }
        let tag = "\"\(file.version)\""
        let disposition = Self.disposition(file.name)
        let range: Range<UInt64>?
        do {
            range = try ByteRange.asked(input.headers.range, ifRange: input.headers.ifRange, tag: tag, size: file.size)
        } catch {
            _ = try? await transfer(.close(file.id))
            throw error
        }
        let part = range ?? 0..<file.size
        // The request is over before its bytes go, so they are asked for by the transfer alone.
        let (service, device) = (service, try caller())
        let bytes = FileBytes(part: part) { offset, length in
            guard
                case .files(.data(let data)) = try await service.answer(
                    .files(.read(file.id, offset: offset, length: length), by: device)),
                data.count == length
            else { throw CancellationError() }
            return data
        } close: {
            _ = try? await service.answer(.files(.close(file.id), by: device))
        }
        let body = HTTPBody(
            bytes, length: .known(Int64(clamping: part.count)), iterationBehavior: .single)
        guard range != nil else {
            return .ok(
                .init(
                    headers: .init(eTag: tag, xContentTypeOptions: "nosniff", contentDisposition: disposition),
                    body: .binary(body)))
        }
        return .partialContent(
            .init(
                headers: .init(
                    eTag: tag, xContentTypeOptions: "nosniff", contentDisposition: disposition,
                    contentRange: "bytes \(part.lowerBound)-\(part.upperBound - 1)/\(file.size)"),
                body: .binary(body)))
    }

    // RFC 6266 with RFC 8187's encoding, which keeps a guest's name out of the field's syntax.
    static func disposition(_ name: String) -> String {
        var plain = CharacterSet.alphanumerics.intersection(CharacterSet(charactersIn: "\0"..."\u{7F}"))
        plain.insert(charactersIn: "-._~")
        return "attachment; filename*=UTF-8''\(name.addingPercentEncoding(withAllowedCharacters: plain) ?? "")"
    }

    // MARK: - Clipboard

    func getClipboard(_ input: Operations.GetClipboard.Input) async throws -> Operations.GetClipboard.Output {
        guard case .text(let text) = try await order(.readClipboard(input.path.machineId)) else {
            throw Self.otherReply
        }
        return .ok(.init(body: .plainText(HTTPBody(text))))
    }

    func setClipboard(_ input: Operations.SetClipboard.Input) async throws -> Operations.SetClipboard.Output {
        guard case .plainText(let body) = input.body else { throw Self.unreadable }
        let data = try await BodyLimit.collect(body, upTo: BodyLimit.text)
        guard let text = String(data: data, encoding: .utf8) else { throw Self.unreadable }
        _ = try await order(.writeClipboard(input.path.machineId, text: text))
        return .noContent
    }

    // MARK: - Terminal

    func openTerminal(_ input: Operations.OpenTerminal.Input) async throws -> Operations.OpenTerminal.Output {
        guard case .json(let body) = input.body, body.publicKey.utf8.count <= 512 else { throw Self.unreadable }
        guard let sockets else {
            throw ProblemError(503, .serviceUnavailable, "This Mac serves no terminals.", fields: [(.retryAfter, "5")])
        }
        guard let run = RemoteCaller.run else { throw ProblemError(.notAdmitted) }
        let (ticket, terminal) = try await sockets.terminal(
            in: input.path.machineId, for: caller(), key: body.publicKey, run: run)
        return .created(
            .init(
                body: .json(
                    .init(
                        socket: .init(
                            path: ticket.path, _protocol: ticket.subprotocol, expiresAt: ticket.expiresAt),
                        userName: terminal.userName, hostName: terminal.hostName, hostKeys: terminal.hostKeys))))
    }

    func acceptHostKeys(_ input: Operations.AcceptHostKeys.Input) async throws -> Operations.AcceptHostKeys.Output {
        guard case .json(let body) = input.body, (1...8).contains(body.fingerprints.count) else {
            throw Self.unreadable
        }
        _ = try await order(.acceptHostKeys(input.path.machineId, fingerprints: body.fingerprints))
        return .noContent
    }
}

extension Components.Schemas.File {
    init(_ file: HomeFile) {
        self.init(
            name: file.name, kind: .init(text: file.kind.rawValue), sizeBytes: file.size.map { .init(clamping: $0) },
            modifiedAt: file.modified)
    }
}

// One range of RFC 9110 section 14.
enum ByteRange {
    // Nil for the whole file: without one, for a file that isn't `ifRange` any more, and for units or lists this Mac
    // doesn't know.
    static func asked(_ field: String?, ifRange: String?, tag: String, size: UInt64) throws -> Range<UInt64>? {
        guard let field, ifRange == nil || ifRange == tag, let match = field.wholeMatch(of: /bytes=(\d*)-(\d*)/)
        else { return nil }
        let bounds = (UInt64(match.1), UInt64(match.2))
        guard match.1.isEmpty == (bounds.0 == nil), match.2.isEmpty == (bounds.1 == nil) else { return nil }
        let range: Range<UInt64>
        switch bounds {
        case (nil, nil): return nil
        case (let first?, nil): range = min(first, size)..<size
        case (nil, let last?): range = size - min(last, size)..<size
        case (let first?, let last?):
            guard first <= last else { return nil }
            range = min(first, size)..<(last < size ? last + 1 : size)
        }
        guard !range.isEmpty else {
            throw ProblemError(
                416, .invalidRequest, "The file has \(size) bytes.", fields: [(.contentRange, "bytes */\(size)")])
        }
        return range
    }
}

// A part of a file, read as the client takes it. The last reference to the iterator ends the transfer, whether it was
// read whole or its client left.
struct FileBytes: AsyncSequence, Sendable {
    typealias Element = ArraySlice<UInt8>

    var part: Range<UInt64>
    var read: @Sendable (UInt64, Int) async throws -> Data
    var close: @Sendable () async -> Void

    func makeAsyncIterator() -> Iterator { Iterator(self) }

    final class Iterator: AsyncIteratorProtocol {
        private let bytes: FileBytes
        private var offset: UInt64

        fileprivate init(_ bytes: FileBytes) {
            self.bytes = bytes
            offset = bytes.part.lowerBound
        }

        deinit {
            let close = bytes.close
            Task { await close() }
        }

        func next() async throws -> ArraySlice<UInt8>? {
            guard offset < bytes.part.upperBound else { return nil }
            let length = Int(Swift.min(bytes.part.upperBound - offset, UInt64(HomeFileRequest.maximumChunk)))
            let data = try await bytes.read(offset, length)
            offset += UInt64(data.count)
            return ArraySlice(data)
        }
    }
}

extension HTTPBody {
    // Its chunks, until none comes for `pause`.
    func failing(after pause: Duration) -> AsyncThrowingStream<ArraySlice<UInt8>, any Error> {
        let reader = BodyReader(makeAsyncIterator())
        return AsyncThrowingStream {
            try await withThrowingTaskGroup(of: ArraySlice<UInt8>?.self) { group in
                group.addTask { try await reader.next() }
                group.addTask {
                    try await Task.sleep(for: pause)
                    throw ProblemError(409, .invalidRequest, "The file stopped coming.")
                }
                defer { group.cancelAll() }
                return try await group.next() ?? nil
            }
        }
    }
}

// Read by one caller at a time.
private final class BodyReader: @unchecked Sendable {
    private var iterator: HTTPBody.AsyncIterator

    init(_ iterator: HTTPBody.AsyncIterator) {
        self.iterator = iterator
    }

    func next() async throws -> ArraySlice<UInt8>? { try await iterator.next() }
}
