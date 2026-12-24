import Foundation
import OSMatesDomain
import OSMatesMobileDomain

extension ApprovalRequest {
    // As the Mac's own panel shows one. Nil for what it can't show in full, which is answered on that Mac.
    init?(_ question: AgentQuestion) {
        guard question.canBeAllowedHere, let id = ApprovalID(question.id), let subject = ApprovalSubject(question),
            let client = AgentClient(question.asker)
        else { return nil }
        self.init(
            id: id, sequence: UInt64(max(0, question.askedAt.timeIntervalSince1970)), client: client,
            subject: subject, createdAt: question.askedAt)
        expiresAt = question.expiresAt
        if let closing = question.closing { close(ApprovalClosing(reason: .init(closing.reason), at: closing.at)) }
        guard durations.map(\.rawValue) == question.durations.map(\.rawValue) else { return nil }
    }
}

extension ApprovalClosing.Reason {
    init(_ reason: QuestionClosing.Reason) {
        switch reason {
        case .allowed: self = .allowed
        case .denied: self = .denied
        case .expired: self = .expired
        case .withdrawn, .other: self = .withdrawn
        case .replaced: self = .replaced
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
        case .newMachines: self = .newMachines
        case .machine(let folders):
            guard let machine = machine() else { return nil }
            self = .machine(
                machine.id, name: machine.name,
                shares: folders.map {
                    OSMatesDomain.SharedFolder(
                        name: URL(filePath: $0.path).lastPathComponent, folder: URL(filePath: $0.path),
                        readOnly: $0.isReadOnly)
                })
        case .folder(let item):
            self = .folder(
                path: item.path, access: item.isInto ? .into : .from, onlyOnce: question.durations == [.once])
        case .file(let item): self = .file(path: item.path, access: item.isInto ? .into : .from)
        case .forward(let asked):
            let forwards = asked.compactMap(PortForward.init)
            guard let machine = machine(), forwards.count == asked.count else { return nil }
            self = .forward(machine.id, name: machine.name, forwards: forwards)
        case .destination(let rule, let reason):
            guard let machine = machine(), let rule = try? EgressRule(rule) else { return nil }
            self = .destination(machine.id, name: machine.name, rule: rule, reason: reason)
        case .usb(let device):
            guard let machine = machine(), let vendor = UInt16(exactly: device.vendorID),
                let product = UInt16(exactly: device.productID)
            else { return nil }
            self = .usb(
                machine.id, name: machine.name,
                device: USBDeviceKey(vendorID: vendor, productID: product, serial: device.serial, name: device.name))
        case .deleteMachine(let count):
            guard let machine = machine() else { return nil }
            self = .deleteMachine(machine.id, name: machine.name, snapshots: count)
        case .other: return nil
        }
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

extension QuestionAnswer {
    init(_ answer: ApprovalAnswer) {
        self =
            switch answer {
            case .deny: .deny
            case .allow(.once): .allow(.once)
            case .allow(.session): .allow(.session)
            case .allow(.day): .allow(.day)
            case .allow(.always): .allow(.always)
            }
    }
}
