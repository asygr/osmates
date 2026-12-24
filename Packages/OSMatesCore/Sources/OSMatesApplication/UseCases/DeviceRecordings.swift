import Foundation
import OSMatesDomain

// Agents' recorded sessions for a device, which reads them and changes none. A device gets a recording's screens and
// its video, never a program's output or a tree.
actor DeviceRecordings {
    private struct Video {
        var id: String
        var began: Date
        var seconds: Double?
        var sha256: String
    }

    // What a closed recording's index says, which no longer changes.
    private struct Facts {
        var video: Video?
        var screens: [String: RecordingIndexLine]
    }

    private struct Steps {
        var items: [ServedRecordingStep]
        var isOpen: Bool
        var readAt: ContinuousClock.Instant
    }

    static let noSuchRecording = ServedProblem(.noSuchRecording, "This Mac no longer has this recording.")
    private static let noSuchMedia = ServedProblem(.noSuchMedia, "This recording has no such picture or video.")
    private static let longestIndex: UInt64 = 64 << 20
    private static let keptSteps = 4
    private static let openStepsAge = Duration.seconds(5)

    private let store: any RecordingStore
    private let trajectory: RecordingTrajectory
    private var facts: [RecordingID: Facts] = [:]
    private var steps: [RecordingID: Steps] = [:]
    // Whole files whose SHA-256 was the index's, by recording and media ID.
    private var checks: [String: Task<Bool, any Error>] = [:]

    init(store: any RecordingStore, audit: any AuditService) {
        self.store = store
        trajectory = RecordingTrajectory(recordings: RecordingReader(store: store), audit: audit)
    }

    func page(of machine: FoundMachine, after: String?, limit: Int) async throws -> ServedRecordings {
        let every = try store.list()
        let all = every.filter { $0.machine == machine.id && $0.open != nil }
            .sorted { ($0.opened, $0.id) > ($1.opened, $1.id) }
        let ids = Set(every.map(\.id))
        facts = facts.filter { ids.contains($0.key) }
        steps = steps.filter { ids.contains($0.key) }
        checks = checks.filter { check in ids.contains { check.key.hasPrefix("\($0)/") } }
        var start = 0
        if let after {
            guard let last = all.firstIndex(where: { $0.id.description == after }) else {
                throw ServedProblem(.invalidRequest, "The list has changed. Start it again.")
            }
            start = last + 1
        }
        var items: [ServedRecording] = []
        for recording in all.dropFirst(start).prefix(limit) { items.append(try await served(recording)) }
        return ServedRecordings(
            items: items, next: start + items.count < all.count ? items.last?.id.description : nil,
            isRecording: (machine.listed.configuration?.recording ?? .off) != .off)
    }

    private func served(_ recording: StoredRecording) async throws -> ServedRecording {
        let video = try? facts(of: recording).video
        var count = recording.close?.calls
        if count == nil { count = try? await steps(of: recording).count }
        return ServedRecording(
            id: recording.id, agent: recording.open?.by?.client ?? "An agent",
            sessionID: recording.open?.by?.session, startedAt: recording.opened, endedAt: recording.close?.date,
            endReason: recording.close.map { Self.words($0.closeReason) }, stepCount: count ?? 0,
            size: recording.bytes, video: video?.id, videoSeconds: video?.seconds)
    }

    private static func words(_ reason: RecordingCloseReason?) -> String {
        switch reason {
        case .sessionEnded: "The agent’s session ended."
        case .settingOff: "Recording was turned off."
        case .machineDeleted: "The machine was deleted."
        case .rolled: "It reached a day or 10,000 calls, and the next recording went on."
        case .osmatesdExit: "OSMates stopped."
        case .leftOpen, nil: "OSMates stopped before it closed the recording."
        }
    }

    private func find(_ id: String, on machine: FoundMachine) throws -> StoredRecording {
        guard let wanted = RecordingID(id),
            let found = try store.list().first(where: { $0.id == wanted && $0.machine == machine.id && $0.open != nil })
        else { throw Self.noSuchRecording }
        return found
    }

    // MARK: - The index

    private func facts(of recording: StoredRecording) throws -> Facts {
        if let known = facts[recording.id] { return known }
        let size = try store.size(of: RecordingFiles.index, of: recording.id, machine: recording.machine)
        guard size <= Self.longestIndex else { throw Self.noSuchRecording }
        let data = try store.read(
            RecordingFiles.index, from: 0, count: Int(size), of: recording.id, machine: recording.machine)
        let lines = RecordingTrajectory.lines(of: data.split(separator: 0x0A).map { Data($0) }).lines.map(\.line)
        var screens: [String: RecordingIndexLine] = [:]
        for line in lines where line.type == .screen {
            if let sha256 = line.sha256, line.file == RecordingFiles.screen(sha256) { screens[sha256] = line }
        }
        let found = Facts(video: Self.longestVideo(in: lines), screens: screens)
        if recording.isClosed { facts[recording.id] = found }
        return found
    }

    // One that is still written, or left no file, can't be played.
    private static func longestVideo(in lines: [RecordingIndexLine]) -> Video? {
        lines.compactMap { end -> Video? in
            guard end.type == .videoEnd, let file = end.file, let number = RecordingFiles.videoNumber(of: file),
                let sha256 = end.sha256,
                let began = end.began.flatMap({
                    try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse($0)
                }) ?? lines.first(where: { $0.type == .video && $0.file == file })?.date
            else { return nil }
            return Video(id: "video-\(number)", began: began, seconds: end.duration, sha256: sha256)
        }
        .max { ($0.seconds ?? 0) < ($1.seconds ?? 0) }
    }

    // MARK: - Steps

    func steps(of id: String, on machine: FoundMachine, after: Int, limit: Int) async throws
        -> (items: [ServedRecordingStep], next: Int?)
    {
        let all = try await steps(of: try find(id, on: machine))
        guard after <= all.count else {
            throw ServedProblem(.invalidRequest, "The list has changed. Start it again.")
        }
        let items = Array(all.dropFirst(after).prefix(limit))
        return (items, after + items.count < all.count ? after + items.count : nil)
    }

    // The same steps the Mac app shows of the agent, from the trail and the index.
    private func steps(of recording: StoredRecording) async throws -> [ServedRecordingStep] {
        if let known = steps[recording.id], known.isOpen != recording.isClosed,
            !known.isOpen || .now - known.readAt < Self.openStepsAge
        {
            return known.items
        }
        let export = try await trajectory.build(recording.id, paths: .relative)
        let video = try? facts(of: recording).video
        let agent = recording.open?.by?.client ?? "An agent"
        let items = export.document.steps.compactMap { step -> ServedRecordingStep? in
            guard let served = ServedStep(step, agent: agent, session: recording.open?.by?.session) else { return nil }
            let picture = step.observation?.results.flatMap(\.content).compactMap(\.source?.path).first
                .map { URL(filePath: $0).deletingPathExtension().lastPathComponent }
            return ServedRecordingStep(
                step: served, picture: picture, videoSeconds: video.flatMap { Self.second(of: served.time, in: $0) })
        }
        if steps.count >= Self.keptSteps, let oldest = steps.min(by: { $0.value.readAt < $1.value.readAt }) {
            steps[oldest.key] = nil
        }
        steps[recording.id] = Steps(items: items, isOpen: export.isOpen, readAt: .now)
        return items
    }

    private static func second(of time: Date, in video: Video) -> Double? {
        let second = time.timeIntervalSince(video.began)
        return second >= 0 && second <= (video.seconds ?? 0) ? second : nil
    }

    // MARK: - Pictures and the video

    func media(_ id: String, of recording: String, on machine: FoundMachine, from offset: UInt64, count: Int)
        async throws -> ServedMediaPart
    {
        let recording = try find(recording, on: machine)
        let facts = try facts(of: recording)
        let file: String
        let sha256: String
        let limit: UInt64
        if let line = facts.screens[id] {
            (file, sha256) = (RecordingFiles.screen(id), id)
            guard let width = line.width, let height = line.height,
                let longest = RecordingFileReader.screenLimit(width: width, height: height)
            else { throw Self.noSuchMedia }
            limit = longest
        } else if let video = facts.video, video.id == id {
            (file, sha256, limit) = (id + ".mp4", video.sha256, RecordingLimits().video)
        } else {
            throw Self.noSuchMedia
        }
        guard let size = try? store.size(of: file, of: recording.id, machine: recording.machine), size <= limit,
            try await isAsRecorded(file, sha256, media: id, of: recording)
        else { throw Self.noSuchMedia }
        let data = try store.read(
            file, from: min(offset, size), count: min(max(count, 0), ServedMediaPart.longest), of: recording.id,
            machine: recording.machine)
        return ServedMediaPart(
            data: data, size: size, sha256: sha256, name: URL(filePath: file).lastPathComponent)
    }

    // Another process of the person's may have written the file since. A video is a gigabyte at most, so it is read
    // whole once and off this actor.
    private func isAsRecorded(_ file: String, _ sha256: String, media: String, of recording: StoredRecording)
        async throws -> Bool
    {
        let key = "\(recording.id)/\(media)"
        if let check = checks[key] { return try await check.value }
        let check = Task.detached { [store] in
            try store.sha256(of: file, of: recording.id, machine: recording.machine) == sha256
        }
        checks[key] = check
        do {
            let isRight = try await check.value
            if !isRight { checks[key] = nil }
            return isRight
        } catch {
            checks[key] = nil
            return false
        }
    }
}

extension ServedStep {
    // Nil for what isn't the agent's. A call that only reads is a step here, as it is in the recording's count.
    init?(_ step: TrajectoryStep, agent: String, session: String?) {
        guard step.source == .agent, let first = step.extra?.osmates.requests?.first,
            let time = step.timestamp.flatMap({
                try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse($0)
            })
        else { return nil }
        let (action, title) =
            step.toolCalls?.first.flatMap { Self.tools[$0.functionName] } ?? (.look, "Read about the machine")
        self.init(
            id: first.seq, time: time, sessionID: session, actor: .agent, actorName: agent, action: action,
            title: title, outcome: Outcome(first.outcome?.result))
    }
}
