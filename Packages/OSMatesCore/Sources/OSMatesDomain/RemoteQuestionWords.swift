import Foundation

// What an Allow of "use again" gives back.
public struct RestoredAccess: Codable, Hashable, Sendable {
    public var scopes: Set<AgentScope>
    public var folders: [FolderAllowance]
    // Nil where it lasts as long as something else, such as the machine it made.
    public var duration: GrantDuration?

    public init(scopes: Set<AgentScope>, folders: [FolderAllowance] = [], duration: GrantDuration? = nil) {
        self.scopes = scopes
        self.folders = folders
        self.duration = duration
    }
}

// A question with what a device is told beside it.
public struct AskedQuestion: Hashable, Sendable {
    public var request: ApprovalRequest
    // The Mac its agent runs on, when it isn't this one.
    public var mac: DeviceReference?
    public var restores: [RestoredAccess]

    public init(_ request: ApprovalRequest, mac: DeviceReference? = nil, restores: [RestoredAccess] = []) {
        self.request = request
        self.mac = mac
        self.restores = restores
    }
}

extension RemoteQuestion {
    public init(_ asked: AskedQuestion, id: String, askedAt: Date) {
        let request = asked.request
        let asker = Asker(request.client, on: asked.mac)
        let agent = Self.name(asker, request.client.kind)
        let machine = request.subject.machineName.map(GuestText.escaped)
        let title: String
        self.id = id
        self.agent = asker
        self.askedAt = askedAt.wholeSeconds
        expiresAt = request.expiresAt.wholeSeconds
        machineName = machine
        if case .machine(let id) = request.subject.target { machineId = id.description }
        durations = Self.durations(of: request)
        risk = .confirm

        switch request.subject {
        case .grant(let grant) where grant.target == .newMachines:
            kind = .createMachines
            title = "Allow \(agent) to create machines?"
            summary = [Part("Create machines, clone them and run throwaway ones on this Mac.")]
            createMachines = Access(
                needed: grant.needed.sorted().map { ScopeOffer(scope: $0, title: Self.newMachines) }, offered: [],
                administrator: nil, shares: nil)
        case .grant(let grant):
            let access = Access(grant)
            kind = .useMachine
            title = "Allow \(agent) to use “\(machine ?? "a machine")”?"
            summary = Self.summary(of: access, on: machine ?? "a machine")
            useMachine = access
        case .useAgain:
            let restoring = Restoring(restores: asked.restores.map { Restoring.Grant($0, on: machine) })
            kind = .useAgain
            title = "Allow \(agent) to use “\(machine ?? "a machine")” again?"
            summary = Self.summary(of: restoring, on: machine ?? "a machine")
            useAgain = restoring
        case .copy(let copy):
            let (host, guest) = (Self.quoting(copy.hostPath), Self.quoting(copy.guestPath))
            let machine = "“\(machine ?? "a machine")”"
            kind = .copyFile
            if copy.direction == .toGuest {
                title = "Allow \(agent) to copy a file from this Mac to \(machine)?"
                summary = [Part("Copy "), host, Part(" from this Mac to "), guest, Part(" in \(machine).")]
            } else {
                title = "Allow \(agent) to copy a file from \(machine) to this Mac?"
                summary = [Part("Copy "), guest, Part(" from \(machine) to "), host, Part(" on this Mac.")]
            }
            if let folder = copy.folder {
                summary += [
                    Part(
                        copy.direction == .toGuest
                            ? " With a time: every copy from the folder " : " With a time: every copy into the folder "),
                    Self.quoting(folder), Part(", without asking again."),
                ]
            }
            copyFile = Copying(
                direction: copy.direction == .toGuest ? .toMachine : .toMac, macPath: host.text, guestPath: guest.text,
                folder: copy.folder.map(GuestText.escaped))
        case .hostFile(let path, let purpose):
            let file = Self.quoting(path)
            kind = .readFile
            title = "Allow \(agent) to read a file on this Mac?"
            summary = [Part("Read "), file, Part(" on this Mac, which \(GuestText.escaped(purpose)).")]
            readFile = Reading(path: file.text, purpose: [Part(GuestText.escaped(purpose))])
        case .deleteMachine(_, _, let snapshots):
            kind = .deleteMachine
            title = "Allow \(agent) to delete “\(machine ?? "a machine")”?"
            let with = snapshots == 0 ? "" : snapshots == 1 ? " and its snapshot" : " and its \(snapshots) snapshots"
            summary = [Part("Delete “\(machine ?? "a machine")”\(with).")]
            deleteMachine = Deleting(snapshotCount: snapshots)
        case .forward(let question):
            kind = .forwardPorts
            title = "Allow \(agent) to forward this Mac’s ports to “\(machine ?? "a machine")”?"
            summary = [Part("Forward ")]
            for (index, forward) in question.forwards.enumerated() {
                let transport = forward.transport == .udp ? " (UDP)" : ""
                summary += [
                    Part(index == 0 ? "" : ", "), Part("localhost:\(forward.hostPort)\(transport)", quotes: .agent),
                    Part(" on this Mac to "), Part(forward.guest.endpoint(forward.guestPort), quotes: .agent),
                ]
            }
            summary = summary.filter { !$0.text.isEmpty } + [Part(" in “\(machine ?? "a machine")”.")]
            forwardPorts = Forwarding(
                forwards: question.forwards.map {
                    .init(
                        transport: $0.transport.rawValue, macPort: Int($0.hostPort), guestAddress: $0.guest.description,
                        guestPort: Int($0.guestPort))
                })
        case .egress(let question):
            let reason = question.shownReason
            kind = .reachAddress
            title = "Allow \(agent) to let “\(machine ?? "a machine")” reach an address?"
            summary = [
                Part("Let “\(machine ?? "a machine")” reach "),
                Part(question.rule.description, quotes: .agent), Part("."),
            ]
            if !reason.isEmpty { summary += [Part(" It says: "), Part(reason, quotes: .agent)] }
            reachAddress = Reaching(question.rule, reason: reason)
        }
        self.title = title
        quickAllow = quickestAllow
        risk = quickAllow == nil ? .confirm : .ordinary
    }

    private static let newMachines = "Create, clone and run throwaway machines"

    private static func durations(of request: ApprovalRequest) -> [DurationOffer]? {
        switch request.subject {
        case .grant: request.durations.map(DurationOffer.init)
        case .copy(let copy): copy.folder == nil ? nil : request.durations.map(DurationOffer.init)
        case .hostFile, .deleteMachine, .useAgain, .forward, .egress: nil
        }
    }

    // A path the agent named.
    private static func quoting(_ text: String) -> Part { Part(GuestText.escaped(text), quotes: .agent) }

    // As the Mac's own window calls it, with the Mac it runs on.
    private static func name(_ asker: Asker, _ kind: AgentClient.Kind) -> String {
        let name =
            switch kind {
            case .team, .apple: "“\(asker.name)”"
            case .adHoc, .unsigned: "“\(asker.name)” (unverified)"
            case .remote: "token “\(asker.name)”"
            case .unidentified, .guest: asker.name
            }
        return asker.device.map { "\(name) on “\($0)”" } ?? name
    }

    private static func summary(of access: Access, on machine: String) -> [Part] {
        var text = "Use “\(machine)”: " + access.needed.map(\.title).joined(separator: "; ") + "."
        if let shares = access.shares {
            text += " Shared with it: " + shares.map(\.words).joined(separator: ", ") + "."
        }
        return [Part(text)]
    }

    private static func summary(of restoring: Restoring, on machine: String) -> [Part] {
        guard !restoring.restores.isEmpty else {
            return [Part("Use “\(machine)” again after its session ended. It asks for what it needs.")]
        }
        let grants = restoring.restores.map { grant in
            var words = grant.scopes.map(\.title).joined(separator: "; ")
            if let shares = grant.shares { words += "; with " + shares.map(\.words).joined(separator: ", ") }
            return grant.duration.map { "\(words) (\($0.title))" } ?? words
        }
        return [
            Part("Use “\(machine)” again after its session ended, with what it had: \(grants.joined(separator: "; ")).")
        ]
    }
}

extension RemoteQuestion.Asker {
    init(_ client: AgentClient, on mac: DeviceReference?) {
        let suffix = mac.map { " on \($0.name)" } ?? ""
        let name = client.name.hasSuffix(suffix) ? String(client.name.dropLast(suffix.count)) : client.name
        self.name = GuestText.escaped(name)
        identity =
            switch client.kind {
            case .team: "signed"
            case .apple: "apple"
            case .adHoc: "adHoc"
            case .unsigned: "unsigned"
            case .unidentified: "unidentified"
            case .guest: "guest"
            case .remote: "remote"
            }
        signer = (client.organization ?? client.signer).map(GuestText.escaped)
        reportedName = client.reportedName.flatMap { $0 == client.name ? nil : GuestText.inlineEscaped($0) }
        device = mac.map { GuestText.escaped($0.name) }
    }
}

extension RemoteQuestion.Access {
    init(_ grant: GrantQuestion) {
        let account = grant.administrator.map(GuestText.escaped)
        func offers(_ scopes: Set<AgentScope>) -> [RemoteQuestion.ScopeOffer] {
            scopes.sorted().map { .init(scope: $0, title: $0.title(administrator: account)) }
        }
        self.init(
            needed: offers(grant.needed), offered: offers(grant.offered.subtracting(grant.needed)),
            administrator: account, shares: grant.shares.isEmpty ? nil : grant.shares.map { .init(FolderAllowance($0)) }
        )
    }
}

extension RemoteQuestion.Restoring.Grant {
    init(_ restored: RestoredAccess, on machine: String?) {
        self.init(
            machineName: machine,
            scopes: restored.scopes.sorted().map { .init(scope: $0, title: $0.title(administrator: nil)) },
            shares: restored.folders.isEmpty ? nil : restored.folders.map { .init($0) },
            duration: restored.duration.map(RemoteQuestion.DurationOffer.init))
    }
}

extension RemoteQuestion.Share {
    init(_ folder: FolderAllowance) {
        self.init(folder: GuestText.escaped(folder.path), isReadOnly: folder.readOnly)
    }

    var words: String { isReadOnly ? "\(folder), read only" : "\(folder), read and write" }
}

extension RemoteQuestion.Reaching {
    init(_ rule: EgressRule, reason: String) {
        let destination =
            switch rule.destination {
            case .name(let pattern): pattern.description
            case .addresses(let range): range.description
            case .host: "this Mac"
            case .preset: rule.description
            }
        self.init(
            destination: destination, transport: rule.transport?.rawValue,
            ports: rule.ports.map { $0.map(\.description).joined(separator: ",") },
            reason: reason.isEmpty ? nil : [.init(reason, quotes: .agent)])
    }
}

extension AgentScope {
    // What an Allow of it gives, for a device that may not know the scope.
    func title(administrator account: String?) -> String {
        switch self {
        case .observe: "See its screen, state and logs"
        case .input: account.map { "Type and click as “\($0)”, an administrator" } ?? "Type and click"
        case .execUser: "Run programs as an account that is not an administrator"
        case .execAdmin:
            account.map { "Run programs as an administrator, “\($0)” or the system" }
                ?? "Run programs as an administrator or the system"
        case .guestFiles: "Read and write its files"
        case .hostTransfer: "Copy files between it and this Mac"
        case .snapshots: "Take and revert snapshots"
        case .lifecycle: "Start, stop, clone, rename and delete it, and grow its disk"
        case .network: "Forward this Mac’s ports to it, and change its network"
        case .usb: "Attach and detach this Mac’s USB devices"
        }
    }
}

// MARK: - What an answer may be

extension RemoteQuestion {
    // Enough for a tap. What isn't here needs the person's confirmation, a scope or a kind that comes later too.
    static let quickScopes: Set<AgentScope> = [.observe, .input, .execUser, .guestFiles, .snapshots]

    private var quickestAllow: RemoteDecision? {
        switch kind {
        case .useMachine:
            guard let access = useMachine, access.shares == nil, !access.needed.isEmpty,
                access.needed.allSatisfy({ Self.quickScopes.contains($0.scope) }),
                durations?.contains(where: { $0.duration == .session }) == true
            else { return nil }
            return RemoteDecision(isAllowed: true, scopes: access.needed.map(\.scope), duration: .session)
        case .useAgain:
            // With nothing to give back, the agent asks for what it needs next.
            let isQuick = useAgain?.restores.allSatisfy { grant in
                grant.shares == nil && grant.duration?.duration == .session
                    && grant.scopes.allSatisfy { Self.quickScopes.contains($0.scope) }
            }
            return isQuick == true ? RemoteDecision(isAllowed: true) : nil
        case .createMachines, .copyFile, .readFile, .deleteMachine, .forwardPorts, .reachAddress:
            return nil
        }
    }

    func offers(_ decision: RemoteDecision) -> Bool {
        let given = Set(decision.scopes ?? [])
        guard decision.isAllowed else { return given.isEmpty && decision.duration == nil }
        if let access = useMachine ?? createMachines {
            guard !given.isEmpty, given.isSubset(of: (access.needed + access.offered).map(\.scope)) else {
                return false
            }
        } else {
            guard given.isEmpty else { return false }
        }
        guard let duration = decision.duration else { return durations == nil || kind == .copyFile }
        return durations?.contains { $0.duration == duration } == true
    }
}

extension ApprovalRequest {
    // The person's decision in the form this Mac takes from its own window. It counts for the question as it stands now.
    public func answer(_ decision: RemoteDecision) -> ApprovalAnswer {
        guard decision.isAllowed else { return .deny }
        var folder: String?
        if case .copy(let copy) = subject, decision.duration != nil { folder = copy.folder }
        return .allow(
            duration: decision.duration, scopes: Set(decision.scopes ?? []), folder: folder, shown: sequence)
    }
}
