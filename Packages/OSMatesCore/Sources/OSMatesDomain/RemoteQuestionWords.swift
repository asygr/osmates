import Foundation

// A question with the Mac its agent runs on, when that isn't this one.
public struct AskedQuestion: Hashable, Sendable {
    public var request: ApprovalRequest
    public var mac: DeviceReference?

    public init(_ request: ApprovalRequest, mac: DeviceReference? = nil) {
        self.request = request
        self.mac = mac
    }
}

extension RemoteQuestion {
    public init(_ asked: AskedQuestion) {
        let request = asked.request
        id = request.id.rawValue
        kind = request.subject.encodedCase
        title = request.subject.plainTitle(for: request.client)
        summary = GuestText.printable(request.subject.summary(for: request.client))
        agent = Asker(request.client, on: asked.mac)
        machineId = request.subject.machine?.description
        machineName = request.subject.machineName.map(GuestText.escaped)
        durations = request.durations
        quickAllow = request.quickAllow
        risk = quickAllow == nil ? .confirm : .ordinary
        askedAt = request.createdAt.wholeSeconds
        expiresAt = request.expiresAt.wholeSeconds
        switch request.subject {
        case .newMachines: break
        case .machine(_, _, let shares):
            machine = Machine(
                shares: shares.map {
                    Share(
                        folder: GuestText.inlineEscaped($0.folder.path(percentEncoded: false)), isReadOnly: $0.readOnly)
                })
        case .folder(let path, let access, _): folder = Place(path: GuestText.inlineEscaped(path), access: access)
        case .file(let path, let access): file = Place(path: GuestText.inlineEscaped(path), access: access)
        case .forward(_, _, let forwards):
            forward = Forwarding(
                forwards: forwards.map {
                    .init(
                        transport: $0.transport.rawValue, macPort: Int($0.hostPort), guestAddress: $0.guest.description,
                        guestPort: Int($0.guestPort))
                })
        case .destination(_, _, let rule, let reason):
            destination = Reaching(rule: rule.description, reason: ApprovalSubject.shownReason(reason))
        case .usb(_, _, let device):
            usb = Device(
                name: GuestText.inlineEscaped(device.displayName), vendorId: Int(device.vendorID),
                productId: Int(device.productID), serial: device.serial.map(GuestText.inlineEscaped))
        case .deleteMachine(_, _, let snapshots): deleteMachine = Deleting(snapshotCount: snapshots)
        }
    }

    func offers(_ decision: RemoteDecision) -> Bool {
        guard decision.isAllowed else { return decision.duration == nil }
        return decision.duration.map(durations.contains) == true
    }
}

extension ApprovalRequest {
    // The one Allow a device gives without its confirmation key. It opens the machine alone, for no longer than the
    // session, where whoever has the screen has the rest anyway (ADR-0282).
    var quickAllow: GrantDuration? {
        guard case .machine(_, _, let shares) = subject, shares.isEmpty, durations.contains(.session) else {
            return nil
        }
        return .session
    }
}

extension ApprovalSubject {
    // Without the paths, addresses and names of devices in the question's own title, since a locked screen shows it.
    func plainTitle(for client: AgentClient) -> String {
        let agent = client.displayName
        let machine = "“\(machineName ?? "")”"
        return switch self {
        case .newMachines, .machine, .deleteMachine: title(for: client, in: .english)
        case .folder(_, .from, _): "Let \(agent) copy files from a folder of this Mac?"
        case .folder(_, .into, _): "Let \(agent) copy files into a folder of this Mac?"
        case .file(_, .from): "Let \(agent) copy a file from your Mac?"
        case .file(_, .into): "Let \(agent) write a file on your Mac?"
        case .forward: "Let \(agent) forward ports of your Mac to \(machine)?"
        case .destination: "Let \(agent) connect \(machine) to a blocked address?"
        case .usb: "Let \(agent) attach a USB device to \(machine)?"
        }
    }

    // All an Allow gives, for a client that doesn't know the kind.
    func summary(for client: AgentClient) -> String {
        title(for: client, in: .english) + " " + detail(for: client, in: .english)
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
