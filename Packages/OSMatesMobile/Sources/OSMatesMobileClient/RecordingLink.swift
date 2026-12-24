import CryptoKit
import Foundation
import OSMatesMobileApplication
import OSMatesMobileDomain
import OSMatesRemoteAPI
import OSMatesRemoteProtocol
import OpenAPIRuntime

extension RemoteMacLink {
    public func recordings(of machineID: String, after cursor: String?) async throws(MacFailure) -> RecordingPage {
        let page = try await call {
            try await client.listRecordings(
                path: .init(machineId: machineID), query: .init(limit: Self.pageLimit, cursor: cursor)
            ).ok.body.json
        }
        return RecordingPage(page.items.map(Recording.init), next: page.nextCursor, isRecording: page.isRecording)
    }

    public func steps(
        of recording: RecordingReference, after cursor: String?
    ) async throws(MacFailure) -> RecordingStepPage {
        let page = try await call {
            try await client.listRecordingSteps(
                path: .init(machineId: recording.machine.machineID, recordingId: recording.recordingID),
                query: .init(limit: Self.pageLimit, cursor: cursor)
            ).ok.body.json
        }
        return RecordingStepPage(
            page.items.map(RecordingStep.init), next: page.nextCursor)
    }

    public func picture(_ id: String, of recording: RecordingReference) async throws(MacFailure) -> MachinePicture {
        try await call {
            let picture = try await client.getRecordingMedia(path: Self.path(id, recording)).ok
            return MachinePicture(
                png: try await Data(collecting: picture.body.binary, upTo: Self.longestPicture),
                tag: picture.headers.eTag)
        }
    }

    public func video(
        _ id: String, of recording: RecordingReference, bytes: Range<Int64>, tag: String?
    ) async throws(MacFailure) -> MediaPart {
        try await call {
            let answer = try await client.getRecordingMedia(
                path: Self.path(id, recording),
                headers: .init(range: "bytes=\(bytes.lowerBound)-\(bytes.upperBound - 1)", ifRange: tag))
            // The whole of it instead is another file than before, or a Mac that knows no ranges.
            guard case .partialContent(let part) = answer else {
                throw MacFailure.refused(MacProblem(code: MacProblem.noSuchMedia, title: ""))
            }
            guard let range = part.headers.contentRange.wholeMatch(of: /bytes (\d+)-(\d+)\/(\d+)/),
                Int64(range.1) == bytes.lowerBound, let total = Int64(range.3)
            else { throw MacFailure.unreachable }
            return MediaPart(
                data: try await Data(collecting: part.body.binary, upTo: bytes.count), totalBytes: total,
                tag: part.headers.eTag)
        }
    }

    private static func path(
        _ media: String, _ recording: RecordingReference
    ) -> Operations.GetRecordingMedia.Input.Path {
        .init(machineId: recording.machine.machineID, recordingId: recording.recordingID, mediaId: media)
    }

    // MARK: - Apple Watch

    public func watches() async throws(MacFailure) -> [PairedWatch] {
        try await call { try await client.getDevice().ok.body.json }.watches.map {
            PairedWatch(id: $0.id, name: $0.name)
        }
    }

    public func addWatch(_ watch: WatchIntroduction, key: OrderKey) async throws(MacFailure) {
        try await call {
            let request = Schemas.WatchRequest(
                name: watch.name, model: watch.model,
                tlsKey: .init(try P256.Signing.PublicKey(x963Representation: watch.tlsKey)),
                answerKey: .init(try P256.Signing.PublicKey(x963Representation: watch.answerKey)),
                sealingKey: .init(try P256.KeyAgreement.PublicKey(x963Representation: watch.sealingKey)))
            _ = try await client.addWatch(headers: .init(idempotencyKey: key.field), body: .json(request)).created
        }
    }

    public func removeWatch(_ id: String) async throws(MacFailure) {
        try await call { _ = try await client.removeWatch(path: .init(watchId: id)).noContent }
    }
}

extension Recording {
    init(_ recording: Schemas.Recording) {
        self.init(
            id: recording.id, agent: recording.agent, startedAt: recording.startedAt, endedAt: recording.endedAt,
            end: recording.endReason?.known.map(End.init), stepCount: recording.stepCount,
            sizeBytes: recording.sizeBytes,
            videos: recording.videos.map { RecordingVideo(id: $0.id, startedAt: $0.startedAt, seconds: $0.seconds) })
    }
}

extension Recording.End {
    init(_ reason: Schemas.Recording.EndReasonPayload.Value1Payload) {
        self =
            switch reason {
            case .sessionEnded: .sessionEnded
            case .recordingTurnedOff: .recordingTurnedOff
            case .machineDeleted: .machineDeleted
            case .limitReached: .limitReached
            case .osmatesStopped: .osmatesStopped
            case .interrupted: .interrupted
            }
    }
}

extension RecordingStep {
    init(_ step: Schemas.RecordingStep) {
        var place: VideoPlace?
        if let id = step.videoId, let second = step.videoSeconds { place = VideoPlace(id, at: second) }
        self.init(ActivityStep(step.step), pictureID: step.pictureId, place: place)
    }
}
