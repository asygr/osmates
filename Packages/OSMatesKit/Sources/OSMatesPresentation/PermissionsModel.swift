import Foundation
import OSMatesApplication
import OSMatesDomain
import Observation

// What each agent's program may do, read again while it shows.
@MainActor
@Observable
public final class PermissionsModel {
    public struct Timing: Sendable {
        // For a change from the command line.
        public var refresh: Duration

        public init(refresh: Duration = .seconds(5)) {
            self.refresh = refresh
        }
    }

    public enum Lasting: Hashable, Sendable {
        case session
        case until(Date)
        case always

        init(_ grant: PermissionGrant) {
            switch grant.duration {
            case .once, .session: self = .session
            case .day, .always: self = grant.expiresAt.map(Lasting.until) ?? .always
            }
        }
    }

    // One thing an agent may do.
    public struct Row: Identifiable, Hashable, Sendable {
        public struct ID: Hashable, Sendable {
            public var client: String
            public var target: PermissionTarget

            public init(client: String, target: PermissionTarget) {
                self.client = client
                self.target = target
            }
        }

        public var id: ID
        public var viewOnly: Bool
        public var lasting: Lasting
        // It may use the machine because it made it.
        public var isMade: Bool

        public init(id: ID, viewOnly: Bool = false, lasting: Lasting, isMade: Bool = false) {
            self.id = id
            self.viewOnly = viewOnly
            self.lasting = lasting
            self.isMade = isMade
        }
    }

    public struct ClientGroup: Identifiable, Hashable, Sendable {
        public var known: KnownClient
        public var rows: [Row]

        public var id: String { known.client.key }
    }

    public enum Selection: Hashable, Sendable {
        case question(WaitingQuestion.ID)
        case row(Row.ID)
        // An agent with nothing allowed.
        case agent(String)
    }

    public struct Failure: Identifiable, Sendable {
        public enum Action: Hashable, Sendable {
            case save, remove
        }

        public let id = UUID()
        public var action: Action
        public var error: any Error
    }

    public private(set) var permissions = AgentPermissions()
    public private(set) var isLoaded = false
    // Why the last read failed: with Try Again before the first, and above the rows it left after.
    public private(set) var problem: (any Error)?
    public var failure: Failure?
    // The Machine picker's choice; nil is every machine.
    public var machine: VirtualMachineID?
    @ObservationIgnored private let access: any AgentAccessService
    @ObservationIgnored private let now: @Sendable () -> Date
    @ObservationIgnored private let timing: Timing
    @ObservationIgnored private var reads = 0

    public init(
        access: any AgentAccessService, now: @escaping @Sendable () -> Date = { .now }, timing: Timing = Timing()
    ) {
        self.access = access
        self.now = now
        self.timing = timing
    }

    // Only the latest read counts, so a slow one never puts back what a later one replaced. Ended grants go here, so
    // one that ends while the list shows goes at the next read.
    public func load() async {
        reads += 1
        let read = reads
        do {
            var permissions = try await access.permissions()
            let now = now()
            permissions.grants.removeAll { $0.isExpired(at: now) }
            guard read == reads else { return }
            if permissions != self.permissions {
                self.permissions = permissions
            }
            if problem != nil {
                problem = nil
            }
            if !isLoaded {
                isLoaded = true
            }
        } catch {
            if read == reads {
                problem = error
            }
        }
    }

    public func follow() async {
        while !Task.isCancelled {
            await load()
            try? await Task.sleep(for: timing.refresh)
        }
    }

    public var groups: [ClientGroup] {
        permissions.clients.map { ClientGroup(known: $0, rows: rows(of: $0.client.key)) }
    }

    // The search matches an agent's name and developer, and what a row names; an agent the search names keeps every
    // row, and one without rows its empty group. The Machine picker keeps the rows of its machine alone.
    public func groups(matching search: String) -> [ClientGroup] {
        let query = SearchQuery(search)
        guard !query.isEmpty || machine != nil else { return groups }
        return groups.compactMap { group in
            let agent = Self.words(of: group.known.client)
            var found = group
            found.rows = group.rows.filter { row in
                (machine == nil || row.id.target.machine == machine)
                    && query.matches(agent + words(of: row.id.target))
            }
            let keepsEmpty = machine == nil && !query.isEmpty && query.matches(agent)
            return found.rows.isEmpty && !keepsEmpty ? nil : found
        }
    }

    // The questions that wait, by the same search and machine; a paired Mac's machines are not this Mac's.
    public func waiting(_ questions: [WaitingQuestion], matching search: String) -> [WaitingQuestion] {
        let query = SearchQuery(search)
        return questions.filter { waiting in
            if let machine {
                guard waiting.mac == nil, waiting.question.subject.machine == machine else { return false }
            }
            return query.matches(
                Self.words(of: waiting.question.client) + [waiting.question.subject.machineName, waiting.macName])
        }
    }

    private static func words(of client: AgentClient) -> [String?] {
        [client.name, client.organization]
    }

    private func words(of target: PermissionTarget) -> [String?] {
        let machine = target.machine.flatMap(name)
        return switch target {
        case .folder(let path, _): [path]
        case .destination(_, let rule): [machine, rule.description]
        case .newMachines, .machine, .forward, .usb, .deletion: [machine]
        }
    }

    // The Machine picker's choices: the library's machines, then the others osmatesd names.
    public func machineFilter(
        library: [(id: VirtualMachineID, name: String)], temporary: Set<VirtualMachineID> = []
    ) -> MachineFilter {
        let listed = Set(library.map(\.id))
        let others = permissions.machineNames.filter { !listed.contains($0.key) }.map {
            AuditedMachine(id: $0.key, names: [$0.value], isEphemeral: temporary.contains($0.key))
        }
        return MachineFilter(library: library, audited: others)
    }

    public func known(_ key: String) -> KnownClient? {
        permissions.clients.first { $0.client.key == key }
    }

    public func name(of machine: VirtualMachineID) -> String? {
        permissions.machineNames[machine]
    }

    // The agent a row belongs to, which the inspector shows and the Agent menu acts on.
    public func agent(of selection: Selection?, among questions: [WaitingQuestion]) -> AgentClient? {
        switch selection {
        case .question(let id)?: questions.first { $0.id == id }?.question.client
        case .row(let row)?: known(row.client)?.client
        case .agent(let key)?: known(key)?.client
        case nil: nil
        }
    }

    // This Mac's record of a row's agent. A paired Mac's question may name a client with the same key here, whose
    // dates are this Mac's, not that Mac's.
    public func known(of selection: Selection?, among questions: [WaitingQuestion]) -> KnownClient? {
        if case .question(let id)? = selection, id.mac != nil { return nil }
        return agent(of: selection, among: questions).flatMap { known($0.key) }
    }

    public func row(_ selection: Selection?) -> Row? {
        guard case .row(let id)? = selection else { return nil }
        return rows(of: id.client).first { $0.id == id }
    }

    private func rows(of client: String) -> [Row] {
        let now = now()
        let grants = Dictionary(
            grouping: permissions.grants.filter { $0.clientKey == client && !$0.isExpired(at: now) }, by: \.target)
        let made = Set(permissions.made.filter { $0.client == client }.map(\.machine))
        let granted = grants.compactMap { target, grants -> Row? in
            guard let longest = grants.max(by: { $0.duration < $1.duration }) else { return nil }
            let isMade = target.isMachine && target.machine.map(made.contains) == true
            let viewOnly = grants.contains(where: \.viewOnly)
            return Row(
                id: Row.ID(client: client, target: target), viewOnly: viewOnly,
                lasting: isMade && !viewOnly ? .always : Lasting(longest), isMade: isMade)
        }
        let onlyMade = made.filter { grants[.machine($0)] == nil }.map {
            Row(id: Row.ID(client: client, target: .machine($0)), lasting: .always, isMade: true)
        }
        return (granted + onlyMade).sorted { order(of: $0.id.target) < order(of: $1.id.target) }
    }

    private func order(of target: PermissionTarget) -> TargetOrder {
        let machine = target.machine.map { name(of: $0) ?? $0.description } ?? ""
        return switch target {
        case .newMachines: TargetOrder(kind: 0, machine: machine, detail: "")
        case .machine: TargetOrder(kind: 1, machine: machine, detail: "")
        case .folder(let path, let access): TargetOrder(kind: 2, machine: path, detail: access.rawValue)
        case .forward(_, let forward): TargetOrder(kind: 3, machine: machine, detail: forward.description)
        case .destination(_, let rule): TargetOrder(kind: 4, machine: machine, detail: rule.description)
        case .usb(_, let device): TargetOrder(kind: 5, machine: machine, detail: device.hexID)
        case .deletion: TargetOrder(kind: 6, machine: machine, detail: "")
        }
    }

    // Whether programs in the machine may ask for its snapshots, reverts and restarts.
    public func guestRequests(on machine: VirtualMachineID) -> Bool {
        rows(of: AgentClient.guestKeyPrefix + machine.description).contains { $0.id.target == .machine(machine) }
    }

    public func setGuestRequests(_ allowed: Bool, on machine: VirtualMachineID) async {
        do {
            if allowed {
                _ = try await access.grant(
                    GrantRequest(client: GuestClient.name, target: .machine(machine), duration: .always))
            } else {
                _ = try await access.revoke(RevokeRequest(client: GuestClient.name, target: .machine(machine)))
            }
            await load()
        } catch {
            failure = Failure(action: allowed ? .save : .remove, error: error)
        }
    }

    // MARK: - The editor

    // The agents Allow an Agent… offers: those that can keep a grant past their session. Programs in a machine have a
    // switch in its settings instead (ADR-0131).
    public var editableClients: [KnownClient] {
        permissions.clients.filter { Self.isEditable($0.client) }
    }

    public static func isEditable(_ client: AgentClient) -> Bool {
        client.kind != .guest && !GrantEditor.durations(of: client).isEmpty
    }

    // A machine is used or only looked at; a yes to anything else has only its length, and comes with its question.
    public func canEdit(_ row: Row) -> Bool {
        guard known(row.id.client).map({ Self.isEditable($0.client) }) == true else { return false }
        return switch row.id.target {
        case .newMachines, .machine, .folder: true
        case .forward, .destination, .usb, .deletion: false
        }
    }

    public var machines: [(id: VirtualMachineID, name: String)] {
        MachineOrder.sorted(permissions.machineNames.map { (id: $0.key, name: $0.value) }, name: \.name, id: \.id)
    }

    public func editor(of row: Row) -> GrantEditor? {
        known(row.id.client).map { GrantEditor(editing: row, of: $0.client) }
    }

    // A failure stays on the editor, which the sheet shows.
    public func save(_ editor: inout GrantEditor) async -> Bool {
        guard let request = editor.request else { return false }
        editor.problem = nil
        do {
            _ = try await access.grant(request)
            await load()
            return true
        } catch {
            editor.problem = Explanation(error)
            await load()
            return false
        }
    }

    public func remove(_ row: Row.ID) async {
        await revoke(RevokeRequest(client: row.client, target: row.target))
    }

    public func removeAll(client: String) async {
        await revoke(RevokeRequest(client: client))
    }

    private func revoke(_ request: RevokeRequest) async {
        do {
            _ = try await access.revoke(request)
            await load()
        } catch {
            failure = Failure(action: .remove, error: error)
        }
    }
}

private struct TargetOrder: Comparable {
    var kind: Int
    var machine: String
    var detail: String

    static func < (lhs: TargetOrder, rhs: TargetOrder) -> Bool {
        if lhs.kind != rhs.kind { return lhs.kind < rhs.kind }
        let machines = lhs.machine.localizedStandardCompare(rhs.machine)
        return machines == .orderedSame ? lhs.detail < rhs.detail : machines == .orderedAscending
    }
}

extension PermissionTarget {
    public var isMachine: Bool {
        if case .machine = self { true } else { false }
    }
}
