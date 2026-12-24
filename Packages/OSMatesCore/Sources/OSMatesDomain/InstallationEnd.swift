import Foundation

// Why osmatesd takes no worker back that installs a creation's system.
public indirect enum InstallationEnd: Codable, Hashable, Sendable, Worded {
    case ended(String)
    case failed(String, Explanation)
    case beingDeleted(String)
    case resumed(String)
    case anotherWorker(String)

    public func description(in words: Wording) -> String {
        switch self {
        case .ended(let name): words("\(name)'s creation ended")
        case .failed(let name, let failure):
            words("\(name)'s creation failed: \(failure.explanation(in: words).problem.clause.quoted)")
        case .beingDeleted(let name): words("\(name)'s creation is being deleted")
        case .resumed(let name): words("a resume installs \(name) again")
        case .anotherWorker(let name): words("another worker installs \(name)")
        }
    }
}
