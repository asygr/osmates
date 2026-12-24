import Foundation

// What keeps an earlier osmatesd running after OSMates was updated.
public enum UpdateHolders: Codable, Hashable, Sendable {
    case running(machines: [String], jobs: Int)
    // Asked before anything names what runs.
    case unnamed
    // A creation osmatesd stopped for the update.
    case creation

    func sentence(in words: Wording) -> String.LocalizationValue {
        switch self {
        case .unnamed:
            "OSMates was updated, and the earlier osmatesd still runs."
        case .creation:
            "osmatesd stopped it for OSMates' update; the next osmatesd goes on with it."
        case .running(let machines, 0) where machines.isEmpty:
            "OSMates was updated, and the earlier osmatesd still runs."
        case .running(let machines, 0):
            "OSMates was updated, and the earlier osmatesd still runs \(words.list(machines))."
        case .running(let machines, 1) where machines.isEmpty:
            "OSMates was updated, and the earlier osmatesd still runs 1 job."
        case .running(let machines, let jobs) where machines.isEmpty:
            "OSMates was updated, and the earlier osmatesd still runs \(jobs) jobs."
        case .running(let machines, 1):
            "OSMates was updated, and the earlier osmatesd still runs \(words.list(machines)) and 1 job."
        case .running(let machines, let jobs):
            "OSMates was updated, and the earlier osmatesd still runs \(words.list(machines)) and \(jobs) jobs."
        }
    }
}
