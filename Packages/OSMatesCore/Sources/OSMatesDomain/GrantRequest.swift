import Foundation

public struct GrantRequest: Codable, Hashable, Sendable {
    public enum Target: Codable, Hashable, Sendable {
        case machine(String)
        case newMachines
    }

    public var client: String
    public var target: Target
    public var scopes: Set<AgentScope>
    public var folders: [FolderAllowance]
    // Session is not offered here: only a question names a session.
    public var duration: GrantDuration
    // Takes the place of every grant the client has on the target, its session grants too, instead of adding to them.
    public var replacing: Bool

    public init(
        client: String, target: Target, scopes: Set<AgentScope>, folders: [FolderAllowance] = [],
        duration: GrantDuration, replacing: Bool = false
    ) {
        self.client = client
        self.target = target
        self.scopes = scopes
        self.folders = folders
        self.duration = duration
        self.replacing = replacing
    }

    // The grants that let a client go ahead, as `osmates agents allow` makes them: that command gives all its folders
    // one mode, so a folder of the other mode takes a second grant of host_transfer.
    public static func allowing(_ ahead: AllowAhead) -> [GrantRequest] {
        let target: Target =
            switch ahead.target {
            case .machine(let id): .machine(id.description)
            case .newMachines: .newMachines
            }
        let modes = [ahead.folders.filter(\.readOnly), ahead.folders.filter { !$0.readOnly }].filter { !$0.isEmpty }
        return (modes.isEmpty ? [[]] : modes).enumerated().map { index, folders in
            GrantRequest(
                client: ahead.client, target: target, scopes: index == 0 ? ahead.scopes : [.hostTransfer],
                folders: folders, duration: ahead.duration)
        }
    }
}
