import Foundation
import OSMatesDomain
import OSMatesMobileDomain

extension AgentQuestion {
    // The Mac's own ID of the question, and which wording of it this is: a change closes one and asks the next.
    var approval: (id: ApprovalID, version: UInt64)? {
        let parts = id.split(separator: "-", maxSplits: 2)
        guard parts.count >= 2, let id = ApprovalID(parts[0...1].joined(separator: "-")) else { return nil }
        guard parts.count == 3 else { return (id, 1) }
        return UInt64(parts[2]).map { (id, $0) }
    }
}

extension ApprovalRequest {
    // As the Mac's own question window shows one. Nil for what it can't show in full, which is answered on that Mac.
    init?(_ question: AgentQuestion) {
        guard question.canBeAllowedHere, let (id, version) = question.approval,
            let subject = ApprovalSubject(question), let client = AgentClient(question.asker)
        else { return nil }
        self.init(
            id: id, sequence: version, client: client, session: .remote(RemoteSessionID()), subject: subject,
            createdAt: question.askedAt, state: ApprovalState(question.closing))
        expiresAt = question.expiresAt
        guard
            durations.map(\.rawValue) == question.durations.map(\.id) || subject.isOneOperation || durations.isEmpty
                || question.durations.isEmpty
        else { return nil }
    }
}

extension ApprovalState {
    init(_ closing: QuestionClosing?) {
        switch closing?.reason {
        case nil: self = .pending
        case .allowed: self = .allowed
        case .denied: self = .denied
        case .expired, .withdrawn, .replaced, .other: self = .expired
        }
    }
}

extension AgentClient {
    // Nil for a program of a kind a later version tells apart.
    init?(_ asker: Asker) {
        let kind: Kind
        var signer: String?
        switch asker.identity {
        case .signed(let by): (kind, signer) = (.team, by)
        case .apple: kind = .apple
        case .adHoc: kind = .adHoc
        case .unsigned: kind = .unsigned
        case .unidentified: kind = .unidentified
        case .guest: kind = .guest
        case .remote: kind = .remote
        case .unknown: return nil
        }
        // The key stays with the Mac that asks, which alone tells programs apart by it.
        self.init(
            key: "", kind: kind, name: asker.device.map { "\(asker.name) on \($0)" } ?? asker.name,
            organization: signer, reportedName: asker.reportedName)
    }
}

extension ApprovalSubject {
    init?(_ question: AgentQuestion) {
        func machine() -> (id: VirtualMachineID, name: String)? {
            question.machineID.flatMap(VirtualMachineID.init).map { ($0, question.machineName ?? "") }
        }
        switch question.subject {
        case .createMachines(let access):
            guard let grant = GrantQuestion(access, of: .newMachines, named: nil) else { return nil }
            self = .grant(grant)
        case .useMachine(let access):
            guard let machine = machine(),
                let grant = GrantQuestion(access, of: .machine(machine.id), named: machine.name)
            else { return nil }
            self = .grant(grant)
        case .useAgain:
            guard let machine = machine() else { return nil }
            self = .useAgain(machine: machine.id, name: machine.name)
        case .copyFile(let copy):
            guard let machine = machine(), let isToMac = copy.isToMac else { return nil }
            self = .copy(
                CopyQuestion(
                    direction: isToMac ? .toMac : .toGuest, machine: machine.id, machineName: machine.name,
                    guestPath: copy.guestPath, hostPath: copy.macPath, folder: copy.folder))
        case .readFile(let path, let purpose): self = .hostFile(path: path, purpose: purpose)
        case .deleteMachine(let count):
            guard let machine = machine() else { return nil }
            self = .deleteMachine(machine: machine.id, name: machine.name, snapshots: count)
        case .forwardPorts(let asked):
            let forwards = asked.compactMap(PortForward.init)
            guard let machine = machine(), forwards.count == asked.count else { return nil }
            self = .forward(ForwardQuestion(machine: machine.id, machineName: machine.name, forwards: forwards))
        case .reachAddress(let asked):
            guard let machine = machine(), let rule = EgressRule(asked) else { return nil }
            self = .egress(
                EgressQuestion(
                    machine: machine.id, machineName: machine.name, rule: rule, reason: asked.reason ?? ""))
        case .other: return nil
        }
    }
}

extension GrantQuestion {
    // Every scope has to be one this version has words for.
    init?(_ access: AgentQuestion.Access, of target: PermissionTarget, named name: String?) {
        let needed = access.needed.compactMap { AgentScope(rawValue: $0.id) }
        let offered = access.offered.compactMap { AgentScope(rawValue: $0.id) }
        guard needed.count == access.needed.count, offered.count == access.offered.count else { return nil }
        self.init(
            target: target, machineName: name, needed: Set(needed), offered: Set(offered),
            shares: access.folders.map {
                OSMatesDomain.SharedFolder(
                    name: URL(filePath: $0.path).lastPathComponent, folder: URL(filePath: $0.path),
                    readOnly: $0.isReadOnly)
            }, administrator: access.administrator)
    }
}

extension PortForward {
    init?(_ forward: AgentQuestion.Forward) {
        guard let transport = ForwardTransport(rawValue: forward.transport),
            let macPort = UInt16(exactly: forward.macPort), let guestPort = UInt16(exactly: forward.guestPort),
            let guest = ForwardTarget(forward.guestAddress ?? "localhost")
        else { return nil }
        self.init(transport: transport, hostPort: macPort, guest: guest, guestPort: guestPort)
    }
}

extension EgressRule {
    // As a rule is written: a transport, the destination and its ports.
    init?(_ asked: AgentQuestion.Destination) {
        let place =
            asked.address == "this Mac"
            ? "host" : IPRange(asked.address)?.isIPv6 == true ? "[\(asked.address)]" : asked.address
        let text = (asked.transport.map { "\($0) " } ?? "") + place + (asked.ports.map { ":\($0)" } ?? "")
        guard let rule = try? EgressRule(text) else { return nil }
        self = rule
    }
}

extension QuestionAnswer {
    init(_ decision: RemoteDecision) {
        self.init(
            isAllowed: decision.isAllowed, scopes: Set((decision.scopes ?? []).map(\.rawValue)),
            duration: decision.duration?.rawValue)
    }
}
