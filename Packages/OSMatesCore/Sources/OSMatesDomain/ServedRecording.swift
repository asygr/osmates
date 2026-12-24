import Foundation

// An agent's recorded session as a device reads it.
public struct ServedRecording: Codable, Hashable, Sendable {
    public var id: RecordingID
    public var agent: String
    public var sessionID: String?
    public var startedAt: Date
    // Nil while it is still recorded, and so is the reason.
    public var endedAt: Date?
    public var endReason: String?
    public var stepCount: Int
    public var size: UInt64
    // The longest it has. A recording gets another video each time the machine is given back to the agent.
    public var video: String?
    public var videoSeconds: Double?

    public init(
        id: RecordingID, agent: String, sessionID: String? = nil, startedAt: Date, endedAt: Date? = nil,
        endReason: String? = nil, stepCount: Int, size: UInt64, video: String? = nil, videoSeconds: Double? = nil
    ) {
        self.id = id
        self.agent = agent
        self.sessionID = sessionID
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.endReason = endReason
        self.stepCount = stepCount
        self.size = size
        self.video = video
        self.videoSeconds = videoSeconds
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
    // In the recording's `video`. Nil outside of it.
    public var videoSeconds: Double?

    public init(step: ServedStep, picture: String? = nil, videoSeconds: Double? = nil) {
        self.step = step
        self.picture = picture
        self.videoSeconds = videoSeconds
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
