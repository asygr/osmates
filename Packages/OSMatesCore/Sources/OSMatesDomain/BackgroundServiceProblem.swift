import Foundation

// Why osmatesd does not run for the app, worded once for the welcome, the library, Settings and `--register-daemon`
// (ADR-0104, ADR-0106). Not registered is no problem: Register is the person's choice.
public enum BackgroundServiceProblem: Codable, Hashable, Sendable {
    case readOnlyVolume
    case waitingForApproval
    case missingFromApp
    case failed(String)
    // An App Intent's, as `init?` stays nil for a service only the person registers (ADR-0180).
    case notRegistered
    // An App Intent in a launch that registers, unregisters or finishes an update, which quits once it is done.
    case changing

    public var explanation: Explanation {
        Explanation(.backgroundService(self))
    }

    func explanation(in words: Wording) -> Explanation {
        switch self {
        case .readOnlyVolume:
            words.explanation(
                problem: """
                    OSMates is open from a disk image or a temporary copy, so it can't run its background service.
                    """,
                suggestion: "Move OSMates to the Applications folder and open it from there.")
        case .waitingForApproval:
            words.explanation(
                problem: "macOS doesn't let OSMates' background service run.",
                suggestion: "Turn on OSMates in System Settings > General > Login Items & Extensions.",
                actions: [.openLoginItems])
        case .missingFromApp:
            words.explanation(
                problem: "This copy of OSMates lacks its background service.", suggestion: "Download OSMates again.")
        case .failed(let reason):
            words.explanation(problem: "macOS didn't register OSMates' background service: \(reason)")
        case .notRegistered:
            words.explanation(
                problem: "OSMates' background service isn't on.", suggestion: "Open OSMates to turn it on.")
        case .changing:
            words.explanation(
                problem: "OSMates is changing its background service.",
                suggestion: "Run the shortcut again in a moment.", kind: .temporary)
        }
    }
}
