import Foundation
import OSMatesApplication
import OSMatesDomain
import OSMatesRemoteAPI
import OSMatesRemoteProtocol
import OpenAPIRuntime

// Agents' recorded sessions, which are only read here.
extension RemoteOperations {
    func listRecordings(_ input: Operations.ListRecordings.Input) async throws -> Operations.ListRecordings.Output {
        let limit = try Page<ServedRecording>.length(input.query.limit)
        guard
            case .recordings(let page) = try await read(
                .recordings(machine: input.path.machineId, after: input.query.cursor, limit: limit))
        else { throw Self.otherReply }
        return .ok(
            .init(
                body: .json(
                    .init(
                        items: page.items.map { .init($0) }, nextCursor: page.next, isRecording: page.isRecording))))
    }

    func listRecordingSteps(
        _ input: Operations.ListRecordingSteps.Input
    ) async throws -> Operations.ListRecordingSteps.Output {
        let limit = try Page<ServedRecordingStep>.length(input.query.limit)
        let after = input.query.cursor.map { Int($0) } ?? 0
        guard let after, after >= 0 else { throw Page<ServedRecordingStep>.expired }
        guard
            case .recordingSteps(let steps, let next) = try await read(
                .recordingSteps(
                    machine: input.path.machineId, recording: input.path.recordingId, after: after, limit: limit))
        else { throw Self.otherReply }
        return .ok(.init(body: .json(.init(items: steps.map { .init($0) }, nextCursor: next.map { String($0) }))))
    }

    func getRecordingMedia(
        _ input: Operations.GetRecordingMedia.Input
    ) async throws -> Operations.GetRecordingMedia.Output {
        let device = try caller()
        let path = input.path
        // osmatesd is asked for each piece, so a device that is removed gets no more of it.
        let part = { @Sendable (offset: UInt64, count: Int) async throws -> ServedMediaPart in
            let read = MachineRead.recordingMedia(
                machine: path.machineId, recording: path.recordingId, media: path.mediaId, from: offset, count: count)
            guard case .recordingMedia(let part) = try await machines(.machines(read, by: device)) else {
                throw Self.otherReply
            }
            return part
        }
        let whole = try await part(0, 0)
        let tag = "\"\(whole.sha256)\""
        let range = try ByteRange.bytes(
            of: input.headers.range, ifRange: input.headers.ifRange, tag: tag, size: whole.size)
        let bytes = range ?? 0..<whole.size
        let next = Shared(bytes.lowerBound)
        let pieces = AsyncThrowingStream<ArraySlice<UInt8>, any Error> {
            let offset = next.withLock { $0 }
            guard offset < bytes.upperBound else { return nil }
            let count = Int(min(bytes.upperBound - offset, UInt64(ServedMediaPart.longest)))
            let piece = try await part(offset, count)
            guard !piece.data.isEmpty, piece.sha256 == whole.sha256 else { throw Self.otherReply }
            next.withLock { $0 += UInt64(piece.data.count) }
            return ArraySlice(piece.data)
        }
        let body = HTTPBody(pieces, length: .known(Int64(bytes.count)), iterationBehavior: .single)
        let disposition = "attachment; filename=\"\(whole.name)\""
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
                    contentRange: "bytes \(bytes.lowerBound)-\(bytes.upperBound - 1)/\(whole.size)"),
                body: .binary(body)))
    }
}

extension Schemas.Recording {
    init(_ recording: ServedRecording) {
        self.init(
            id: recording.id.description, agent: GuestText.printable(recording.agent),
            sessionId: recording.sessionID, startedAt: recording.startedAt, endedAt: recording.endedAt,
            endReason: recording.endReason.map { .init(Self.code(of: $0)) }, stepCount: recording.stepCount,
            sizeBytes: .init(clamping: recording.size),
            videos: recording.videos.map { .init(id: $0.id, startedAt: $0.startedAt, seconds: $0.seconds) })
    }

    private static func code(of reason: RecordingCloseReason) -> EndReasonPayload.Value1Payload {
        switch reason {
        case .sessionEnded: .sessionEnded
        case .settingOff: .recordingTurnedOff
        case .machineDeleted: .machineDeleted
        case .rolled: .limitReached
        case .osmatesdExit: .osmatesStopped
        case .leftOpen: .interrupted
        }
    }
}

extension Schemas.RecordingStep {
    init(_ step: ServedRecordingStep) {
        self.init(
            step: .init(step.step), pictureId: step.picture, videoId: step.place?.video,
            videoSeconds: step.place?.second)
    }
}
