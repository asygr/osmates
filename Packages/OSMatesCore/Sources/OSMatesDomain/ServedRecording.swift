import Foundation

// An agent's recorded session as a device reads it.
public struct ServedRecording: Codable, Hashable, Sendable {
    public var id: RecordingID
    public var agent: String
    public var sessionID: String?
    public var startedAt: Date
    // Nil while it is still recorded, and so is the reason.
    public var endedAt: Date?
    public var endReason: RecordingCloseReason?
    public var stepCount: Int
    public var size: UInt64
    // In order. A recording gets another each time the machine is given back to the agent.
    public var videos: [ServedVideo]

    public init(
        id: RecordingID, agent: String, sessionID: String? = nil, startedAt: Date, endedAt: Date? = nil,
        endReason: RecordingCloseReason? = nil, stepCount: Int, size: UInt64, videos: [ServedVideo] = []
    ) {
        self.id = id
        self.agent = agent
        self.sessionID = sessionID
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.endReason = endReason
        self.stepCount = stepCount
        self.size = size
        self.videos = videos
    }
}

public struct ServedVideo: Codable, Hashable, Sendable {
    public var id: String
    public var startedAt: Date
    // Nil when osmatesd was lost before the video's end.
    public var seconds: Double?

    public init(id: String, startedAt: Date, seconds: Double?) {
        self.id = id
        self.startedAt = startedAt
        self.seconds = seconds
    }

    // Nil for a time it doesn't show.
    public func place(of time: Date) -> ServedVideoPlace? {
        let second = time.timeIntervalSince(startedAt)
        guard let seconds, second >= 0, second <= seconds else { return nil }
        return ServedVideoPlace(video: id, second: second)
    }
}

public struct ServedVideoPlace: Codable, Hashable, Sendable {
    public var video: String
    public var second: Double

    public init(video: String, second: Double) {
        self.video = video
        self.second = second
    }
}

public struct ServedRecordings: Codable, Hashable, Sendable {
    // Newest first.
    public var items: [ServedRecording]
    public var next: String?
    public var isRecording: Bool

    public init(items: [ServedRecording], next: String?, isRecording: Bool) {
        self.items = items
        self.next = next
        self.isRecording = isRecording
    }
}

public struct ServedRecordingStep: Codable, Hashable, Sendable {
    public var step: ServedStep
    public var picture: String?
    // Nil when no video shows it.
    public var place: ServedVideoPlace?

    public init(step: ServedStep, picture: String? = nil, place: ServedVideoPlace? = nil) {
        self.step = step
        self.picture = picture
        self.place = place
    }
}

public struct ServedMediaPart: Codable, Hashable, Sendable {
    public static let longest = 1 << 20

    public var data: Data
    // Of the whole file.
    public var size: UInt64
    public var sha256: String
    public var name: String

    public init(data: Data, size: UInt64, sha256: String, name: String) {
        self.data = data
        self.size = size
        self.sha256 = sha256
        self.name = name
    }
}
