import Foundation
import OSMatesRemoteAPI
import OSMatesRemoteProtocol
import OpenAPIRuntime

// What is in one of a machine's folders.
public struct FakeFile: Sendable {
    public enum Content: Sendable {
        case folder
        case link
        case data(Data)
    }

    public var content: Content
    public var modifiedAt: Date

    public init(_ content: Content, modifiedAt: Date) {
        self.content = content
        self.modifiedAt = modifiedAt
    }

    fileprivate func schema(_ name: String) -> Components.Schemas.File {
        switch content {
        case .folder: .init(name: name, kind: .init(.folder), modifiedAt: modifiedAt)
        case .link: .init(name: name, kind: .init(.link), modifiedAt: modifiedAt)
        case .data(let data):
            .init(name: name, kind: .init(.file), sizeBytes: Int64(data.count), modifiedAt: modifiedAt)
        }
    }

    fileprivate var isFolder: Bool { if case .folder = content { true } else { false } }
}

// A file of a machine, by the names from the folder on.
struct FakePath: Hashable, Sendable {
    var machine: String
    var folder: String
    var names: [String]

    init(_ machine: String, _ folder: Components.Schemas.FolderKind, _ path: String?) throws {
        self.machine = machine
        self.folder = folder.text
        names = (path ?? "").split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        if names == [""] { names = [] }
        guard !names.contains(""), !names.contains(".") else {
            throw ProblemError(400, .invalidRequest, "This isn’t a path.")
        }
        guard !names.contains("..") else {
            throw ProblemError(409, .outsideHome, "This is outside the home folder.")
        }
    }
}

extension FakeAPI {
    // Where what comes from a machine fails or waits, for the states an app shows. After 0 bytes that is every answer.
    public enum Transfers: Sendable {
        case go
        // This many bytes, then nothing.
        case stall(after: Int)
        // This many bytes, then the connection ends.
        case breakOff(after: Int)
    }

    public func set(transfers: Transfers) { state.withLock { $0.transfers = transfers } }

    // Why nothing inside this machine can be reached. Nil lets it go on.
    public func set(guestProblem problem: ProblemError?, of machineID: String) {
        state.withLock { state in
            state.contents.guestProblems[machineID] = problem
            if state.contents.pace != nil { state.contents.updateActions() }
        }
        events.publish(.init(.machineChanged), .init(machineId: machineID, changed: [.init(.summary)]))
    }

    public func file(_ path: String, in folder: String, of machineID: String) -> Data? {
        let file = state.withLock { $0.contents.files[machineID]?[folder]?[path] }
        if case .data(let data) = file?.content { return data }
        return nil
    }

    func reach(_ machineID: String) throws {
        let machine = try machine(machineID)
        guard FakeScreens.isOn(machine) else {
            throw ProblemError(409, .machineNotRunning, "“\(machine.summary.name)” isn’t running.")
        }
        if let problem = state.withLock({ $0.contents.guestProblems[machineID] }) { throw problem }
    }

    public func listFiles(_ input: Operations.ListFiles.Input) async throws -> Operations.ListFiles.Output {
        let place = try FakePath(input.path.machineId, input.query.folder, input.query.path)
        try reach(place.machine)
        try await go(on: 0)
        let files = try files(in: place)
        let path = place.names.joined(separator: "/")
        let prefix = path.isEmpty ? "" : path + "/"
        let items = files.compactMap { key, file -> Schemas.File? in
            guard key.hasPrefix(prefix) else { return nil }
            let name = String(key.dropFirst(prefix.count))
            return name.isEmpty || name.contains("/") ? nil : file.schema(name)
        }.sorted { first, second in
            let (isFolder, isOtherFolder) = (first.kind.known == .folder, second.kind.known == .folder)
            return isFolder == isOtherFolder ? first.name < second.name : isFolder
        }
        let (page, next) = try Self.page(items, input.query.limit, input.query.cursor) { $0.name }
        return .ok(.init(body: .json(.init(items: page, nextCursor: next))))
    }

    // What the machine has below one of its folders, once `place` is a folder there.
    private func files(in place: FakePath) throws -> [String: FakeFile] {
        let files = state.withLock { $0.contents.files[place.machine]?[place.folder] ?? [:] }
        guard place.names.isEmpty || files[place.names.joined(separator: "/")]?.isFolder == true else {
            throw ProblemError(404, .noSuchFile, "There is no such folder.")
        }
        return files
    }

    public func uploadFile(_ input: Operations.UploadFile.Input) async throws -> Operations.UploadFile.Output {
        guard case .binary(let body) = input.body else { throw ProblemError(400, .invalidRequest, "No file.") }
        let place = try FakePath(input.path.machineId, input.query.folder, input.query.path)
        try reach(place.machine)
        _ = try files(in: place)
        var data = Data()
        for try await chunk in body {
            data += chunk
            try await go(on: data.count)
        }
        let file = FakeFile(.data(data), modifiedAt: now())
        let prefix = place.names.isEmpty ? "" : place.names.joined(separator: "/") + "/"
        let name = state.withLock { state in
            let files = state.contents.files[place.machine]?[place.folder] ?? [:]
            let name = Self.freeName(input.query.name) { files[prefix + $0] != nil }
            state.contents.files[place.machine, default: [:]][place.folder, default: [:]][prefix + name] = file
            return name
        }
        return .created(.init(body: .json(file.schema(name))))
    }

    // As Finder does it.
    private static func freeName(_ name: String, isTaken: (String) -> Bool) -> String {
        guard isTaken(name) else { return name }
        let dot = name.lastIndex(of: ".").flatMap { $0 == name.startIndex ? nil : $0 } ?? name.endIndex
        var number = 2
        while isTaken("\(name[..<dot]) \(number)\(name[dot...])") { number += 1 }
        return "\(name[..<dot]) \(number)\(name[dot...])"
    }

    public func downloadFile(_ input: Operations.DownloadFile.Input) async throws -> Operations.DownloadFile.Output {
        let place = try FakePath(input.path.machineId, input.query.folder, input.query.path)
        try reach(place.machine)
        let path = place.names.joined(separator: "/")
        guard let data = file(path, in: place.folder, of: place.machine) else {
            throw ProblemError(404, .noSuchFile, "There is no such file.")
        }
        let name = place.names.last?.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? ""
        let disposition = "attachment; filename*=UTF-8''\(name)"
        guard input.headers.ifRange == nil || input.headers.ifRange == Self.fileTag,
            let range = input.headers.range?.wholeMatch(of: /bytes=(\d+)-/), let start = Int(range.1),
            start < data.count
        else {
            return .ok(
                .init(
                    headers: .init(
                        eTag: Self.fileTag, xContentTypeOptions: "nosniff", contentDisposition: disposition),
                    body: .binary(body(data, from: 0))))
        }
        return .partialContent(
            .init(
                headers: .init(
                    eTag: Self.fileTag, xContentTypeOptions: "nosniff", contentDisposition: disposition,
                    contentRange: "bytes \(start)-\(data.count - 1)/\(data.count)"),
                body: .binary(body(data, from: start))))
    }

    private static let fileTag = "\"f1\""

    private func body(_ data: Data, from start: Int) -> HTTPBody {
        if case .go = state.withLock({ $0.transfers }) { return HTTPBody(Data(data[start...])) }
        let pieces = AsyncThrowingStream { [self] () async throws -> ArraySlice<UInt8>? in
            let offset = state.withLock { state in
                defer { state.sent += 16 << 10 }
                return state.sent
            }
            guard start + offset < data.count else { return nil }
            try await go(on: offset)
            return ArraySlice(data[(start + offset)...].prefix(16 << 10))
        }
        state.withLock { $0.sent = 0 }
        return HTTPBody(pieces, length: .known(Int64(data.count - start)))
    }

    func go(on count: Int) async throws {
        while true {
            switch state.withLock({ $0.transfers }) {
            case .stall(let limit) where count >= limit: try await Task.sleep(for: .milliseconds(50))
            case .breakOff(let limit) where count >= limit: throw URLError(.networkConnectionLost)
            default: return
            }
        }
    }
}
