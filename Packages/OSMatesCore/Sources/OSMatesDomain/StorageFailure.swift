import Foundation

// A record of osmatesd's own that could not be read or saved.
public indirect enum StorageFailure: Codable, Hashable, Sendable, Worded {
    public enum Record: String, Codable, Hashable, Sendable {
        case remoteSettings, remoteTokens, passkeys, cloudClients, agentPermissions
    }

    case notRead(Record, FailureReason)
    case notSaved(Record, FailureReason)

    public func description(in words: Wording) -> String {
        switch self {
        case .notRead(.remoteSettings, let reason): words("Remote's settings cannot be read: \(words.reason(reason))")
        case .notRead(.remoteTokens, let reason): words("Remote's tokens cannot be read: \(words.reason(reason))")
        case .notRead(.passkeys, let reason): words("Remote's passkeys cannot be read: \(words.reason(reason))")
        case .notRead(.cloudClients, let reason): words("Cloud clients cannot be read: \(words.reason(reason))")
        case .notRead(.agentPermissions, let reason): words("The permissions cannot be read: \(words.reason(reason))")
        case .notSaved(.remoteSettings, let reason): words("Remote's settings cannot be saved: \(words.reason(reason))")
        case .notSaved(.remoteTokens, let reason): words("Remote's tokens cannot be saved: \(words.reason(reason))")
        case .notSaved(.passkeys, let reason): words("Remote's passkeys cannot be saved: \(words.reason(reason))")
        case .notSaved(.cloudClients, let reason): words("Cloud clients cannot be saved: \(words.reason(reason))")
        case .notSaved(.agentPermissions, let reason): words("The permissions cannot be saved: \(words.reason(reason))")
        }
    }
}
