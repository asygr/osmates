import Foundation

// An agent's recorded session on a Mac, which is only read.
public struct Recording: Hashable, Sendable, Identifiable {
    public var id: String
    public var agent: String
    public var startedAt: Date
    // Nil while it is still recorded.
    public var endedAt: Date?
    // Nil also for one this app doesn't know.
    public var end: End?
    public var stepCount: Int
    public var sizeBytes: Int64
    // In order. Without one it is pictures.
    public var videos: [RecordingVideo]

    public enum End: Hashable, Sendable {
        case sessionEnded, recordingTurnedOff, machineDeleted, limitReached, osmatesStopped, interrupted
    }

    public init(
        id: String, agent: String, startedAt: Date, endedAt: Date? = nil, end: End? = nil, stepCount: Int,
        sizeBytes: Int64, videos: [RecordingVideo] = []
    ) {
        self.id = id
        self.agent = agent
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.end = end
        self.stepCount = stepCount
        self.sizeBytes = sizeBytes
        self.videos = videos
    }
}

public struct RecordingVideo: Hashable, Sendable, Identifiable {
    public var id: String
    public var startedAt: Date
    public var seconds: Double?

    public init(id: String, startedAt: Date, seconds: Double? = nil) {
        self.id = id
        self.startedAt = startedAt
        self.seconds = seconds
    }
}

public struct VideoPlace: Hashable, Sendable {
    public var videoID: String
    public var second: Double

    public init(_ videoID: String, at second: Double) {
        self.videoID = videoID
        self.second = second
    }
}

public struct RecordingPage: Hashable, Sendable {
    // Newest first.
    public var recordings: [Recording]
    public var next: String?
    // New sessions are recorded.
    public var isRecording: Bool

    public init(_ recordings: [Recording], next: String? = nil, isRecording: Bool) {
        self.recordings = recordings
        self.next = next
        self.isRecording = isRecording
    }
}

public struct RecordingStep: Hashable, Sendable, Identifiable {
    public var step: ActivityStep
    public var pictureID: String?
    // Nil for one no video shows.
    public var place: VideoPlace?

    public var id: String { step.id }

    public init(_ step: ActivityStep, pictureID: String? = nil, place: VideoPlace? = nil) {
        self.step = step
        self.pictureID = pictureID
        self.place = place
    }
}

public struct RecordingStepPage: Hashable, Sendable {
    // Oldest first.
    public var steps: [RecordingStep]
    public var next: String?

    public init(_ steps: [RecordingStep], next: String? = nil) {
        self.steps = steps
        self.next = next
    }
}

// Bytes of a recording's video, and what they are a part of.
public struct MediaPart: Hashable, Sendable {
    public var data: Data
    public var totalBytes: Int64
    // Another one is another file.
    public var tag: String?

    public init(data: Data, totalBytes: Int64, tag: String?) {
        self.data = data
        self.totalBytes = totalBytes
        self.tag = tag
    }
}

public struct RecordingReference: Hashable, Sendable {
    public var machine: MachineReference
    public var recordingID: String

    public init(_ recordingID: String, of machine: MachineReference) {
        self.recordingID = recordingID
        self.machine = machine
    }
}
