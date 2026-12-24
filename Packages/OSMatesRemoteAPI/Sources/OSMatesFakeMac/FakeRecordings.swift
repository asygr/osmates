import CryptoKit
import Foundation
import OSMatesRemoteAPI
import OSMatesRemoteProtocol
import OpenAPIRuntime

extension FakeAPI {
    private func recorded(_ id: String, of machineID: String) throws -> FakeContents.Recorded {
        let machine = try machine(machineID).summary.id
        guard let found = state.withLock({ $0.contents.recordings[machine]?.first { $0.recording.id == id } }) else {
            throw ProblemError(404, .noSuchRecording, "The Mac no longer has this recording.")
        }
        return found
    }

    public func listRecordings(_ input: Operations.ListRecordings.Input) async throws
        -> Operations.ListRecordings.Output
    {
        let id = try machine(input.path.machineId).summary.id
        let (recordings, isRecording) = state.withLock {
            ($0.contents.recordings[id, default: []].map(\.recording), $0.contents.recorded.contains(id))
        }
        let (page, next) = try Self.page(recordings, input.query.limit, input.query.cursor) { $0.id }
        return .ok(.init(body: .json(.init(items: page, nextCursor: next, isRecording: isRecording))))
    }

    public func listRecordingSteps(_ input: Operations.ListRecordingSteps.Input) async throws
        -> Operations.ListRecordingSteps.Output
    {
        let found = try recorded(input.path.recordingId, of: input.path.machineId)
        let (page, next) = try Self.page(found.steps, input.query.limit, input.query.cursor) { $0.step.id }
        return .ok(.init(body: .json(.init(items: page, nextCursor: next))))
    }

    public func getRecordingMedia(_ input: Operations.GetRecordingMedia.Input) async throws
        -> Operations.GetRecordingMedia.Output
    {
        let found = try recorded(input.path.recordingId, of: input.path.machineId)
        guard let data = found.media[input.path.mediaId] else {
            throw ProblemError(404, .noSuchMedia, "The recording has no such file.")
        }
        let tag = "\"\(Data(SHA256.hash(data: data)).base64URL)\""
        let name = found.recording.videos.contains { $0.id == input.path.mediaId } ? "video.mp4" : "screen.png"
        let disposition = "attachment; filename=\"\(name)\""
        let range = try ByteRange.bytes(
            of: input.headers.range, ifRange: input.headers.ifRange, tag: tag, size: UInt64(data.count))
        guard let range else {
            return .ok(
                .init(
                    headers: .init(eTag: tag, xContentTypeOptions: "nosniff", contentDisposition: disposition),
                    body: .binary(HTTPBody(data))))
        }
        let part = data.dropFirst(Int(range.lowerBound)).prefix(range.count)
        return .partialContent(
            .init(
                headers: .init(
                    eTag: tag, xContentTypeOptions: "nosniff", contentDisposition: disposition,
                    contentRange: "bytes \(range.lowerBound)-\(range.upperBound - 1)/\(data.count)"),
                body: .binary(HTTPBody(Data(part)))))
    }
}
