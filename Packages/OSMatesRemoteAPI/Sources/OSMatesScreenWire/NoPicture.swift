// The first byte of a Status message while there is no picture. A byte that isn't here comes from a later version.
public enum NoPicture: UInt8, CaseIterable, Sendable {
    // The guest agent's, by the numbers it has for them.
    case displayAsleep = 1
    case captureSuspended = 2
    case screenRecordingNotAllowed = 3
    case loginWindow = 5
    case locked = 6
    case loginScreen = 7
    case nobodySignedIn = 8
    case consent = 13
    case consentRefused = 14
    case unsupportedFormat = 17
    case displayTooLarge = 18
    case captureFailed = 19
    case noDisplay = 20
    case waylandUnsupported = 21
    // The Mac's own.
    case agentNotUp = 65
    case agentTooOld = 66
    case encoderUnavailable = 68
}
