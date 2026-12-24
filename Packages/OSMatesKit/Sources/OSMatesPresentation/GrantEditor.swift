import OSMatesDomain

// Allow an Agent…, Edit… and a machine's settings share it.
public struct GrantEditor: Hashable, Sendable {
    // An agent OSMates has seen, or a program the person chose by its path.
    public enum Agent: Hashable, Sendable {
        case known(AgentClient)
        case program(String)
    }

    // A folder keeps its path while the person picks which way files go.
    public enum Place: Hashable, Sendable {
        case newMachines
        case machine(VirtualMachineID)
        case folder(String)
    }

    public var agent: Agent? {
        didSet {
            if !durations.contains(duration), let longest = durations.first {
                duration = longest
            }
        }
    }
    public var place: Place?
    public var viewOnly = false
    public var access = FolderAccess.from
    public var duration = GrantDuration.always
    public var problem: Explanation?
    // Allow an Agent… picks the agent, and the machine unless its own settings opened it.
    public let isNew: Bool
    public let picksPlace: Bool
    private var start: GrantRequest?

    public init(place: Place? = nil) {
        self.place = place
        isNew = true
        picksPlace = place == nil
    }

    public init(for client: AgentClient) {
        self.init()
        agent = .known(client)
        duration = durations.first ?? .day
    }

    init(editing row: PermissionsModel.Row, of client: AgentClient) {
        agent = .known(client)
        isNew = false
        picksPlace = false
        switch row.id.target {
        case .newMachines: place = .newMachines
        case .folder(let path, let way):
            place = .folder(path)
            access = way
        case .machine(let id): place = .machine(id)
        case .forward, .destination, .usb, .deletion: place = nil
        }
        viewOnly = row.viewOnly
        let offered = Self.durations(of: client)
        duration =
            switch row.lasting {
            case .until where offered.contains(.day): .day
            case .always, .until, .session: offered.first ?? .day
            }
        // A session's yes becomes a lasting one, so saving it unchanged is a change.
        start = row.lasting == .session ? nil : Self.request(agent, target, viewOnly: viewOnly, duration: duration)
    }

    public var client: AgentClient? {
        if case .known(let client)? = agent { client } else { nil }
    }

    public var program: String? {
        if case .program(let path)? = agent { path } else { nil }
    }

    public var target: PermissionTarget? {
        switch place {
        case .newMachines?: .newMachines
        case .machine(let id)?: .machine(id)
        case .folder(let path)?: .folder(path: path, access: access)
        case nil: nil
        }
    }

    // The longest first; osmatesd checks a program chosen by its path against its signature.
    public var durations: [GrantDuration] {
        client.map(Self.durations) ?? [.always, .day]
    }

    static func durations(of client: AgentClient) -> [GrantDuration] {
        [.always, .day].filter { $0 <= client.kind.longest }
    }

    // Nil while something is missing or nothing changed.
    public var request: GrantRequest? {
        let request = Self.request(agent, target, viewOnly: viewOnly, duration: duration)
        return request == start ? nil : request
    }

    private static func request(
        _ agent: Agent?, _ target: PermissionTarget?, viewOnly: Bool, duration: GrantDuration
    ) -> GrantRequest? {
        guard let agent, let target else { return nil }
        let client =
            switch agent {
            case .known(let client): client.key
            case .program(let path): path
            }
        return GrantRequest(
            client: client, target: target, viewOnly: viewOnly && target.isMachine, duration: duration)
    }
}
