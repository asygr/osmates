import Foundation

// Why the app did not finish its update (ADR-0093 points 8 and 9).
public indirect enum UpdateFailure: Codable, Hashable, Sendable, Worded {
    case anotherFinish(process: Int32?)
    case otherCopy(version: String, application: String)
    case serviceSilent(Duration, last: FailureReason?)
    case answeredByAnother(Duration, String)
    // The step's reason is the earlier build's, in English (ADR-0093 point 14).
    case stepFailed(String, reason: String?)
    case stillRegistered

    public func description(in words: Wording) -> String {
        switch self {
        case .anotherFinish(let process?):
            words("Another OSMates finishes the update (process \(String(process))).")
        case .anotherFinish(nil): words("Another OSMates finishes the update.")
        case .otherCopy(let version, let application):
            words("OSMates \(version) at \(application) runs the service; open that copy to finish.")
        case .serviceSilent(let limit, let last?):
            words("The new osmatesd did not answer within \(words.duration(limit)): \(words.clause(last)).")
        case .serviceSilent(let limit, nil):
            words("The new osmatesd did not answer within \(words.duration(limit)).")
        case .answeredByAnother(let limit, let identity):
            words("The new osmatesd did not answer within \(words.duration(limit)): \(identity) answered.")
        case .stepFailed(let item, let reason?): words("\(item): \(reason)")
        case .stepFailed(let item, nil): words("\(item): its step failed")
        case .stillRegistered: words("macOS still had osmatesd's earlier registration.")
        }
    }
}
