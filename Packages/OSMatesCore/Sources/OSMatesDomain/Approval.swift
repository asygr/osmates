import Foundation

public struct ApprovalID: Hashable, Sendable, Codable, LosslessStringConvertible {
    public let rawValue: String

    public init() {
        rawValue = "apr-" + UUID().uuidString.lowercased().filter(\.isHexDigit).prefix(12)
    }

    public init?(_ description: String) {
        guard description.hasPrefix("apr-"), description.dropFirst(4).isASCIIHex(count: 12, allowingUppercase: false)
        else { return nil }
        rawValue = description
    }

    public var description: String { rawValue }

    public init(from decoder: any Decoder) throws {
        let text = try decoder.singleValueContainer().decode(String.self)
        guard let id = ApprovalID(text) else {
            throw DecodingError.dataCorrupted(
                DecodingError.Context(codingPath: decoder.codingPath, debugDescription: "\(text) is not a question id.")
            )
        }
        self = id
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }
}

// What a question asks, with what its panel shows. A yes is for exactly this (ADR-0282).
public enum ApprovalSubject: Codable, Hashable, Sendable {
    case newMachines
    // The Mac's folders the machine shares are part of the yes.
    case machine(VirtualMachineID, name: String, shares: [SharedFolder])
    // On every machine the client uses, and for this time alone where the folder is wide or hidden.
    case folder(path: String, access: FolderAccess, onlyOnce: Bool = false)
    // One item of a folder too wide to ask about.
    case file(path: String, access: FolderAccess)
    case forward(VirtualMachineID, name: String, forwards: [PortForward])
    // The reason is the model's words.
    case destination(VirtualMachineID, name: String, rule: EgressRule, reason: String)
    case usb(VirtualMachineID, name: String, device: USBDeviceKey)
    case deleteMachine(VirtualMachineID, name: String, snapshots: Int)

    // What a yes grants, and what a no refuses.
    public var targets: [PermissionTarget] {
        switch self {
        case .newMachines: [.newMachines]
        case .machine(let machine, _, _): [.machine(machine)]
        case .folder(let path, let access, _), .file(let path, let access): [.folder(path: path, access: access)]
        case .forward(let machine, _, let forwards): forwards.map { .forward(machine, $0) }
        case .destination(let machine, _, let rule, _): [.destination(machine, rule)]
        case .usb(let machine, _, let device): [.usb(machine, USBDeviceSelector(device))]
        case .deleteMachine(let machine, _, _): [.deletion(machine)]
        }
    }

    public var machine: VirtualMachineID? {
        targets.first?.machine
    }

    public var machineName: String? {
        switch self {
        case .newMachines, .folder, .file: nil
        case .machine(_, let name, _), .forward(_, let name, _), .destination(_, let name, _, _),
            .usb(_, let name, _), .deleteMachine(_, let name, _):
            name
        }
    }

    // What the person may choose, the preselected one first.
    public func durations(for client: AgentClient) -> [GrantDuration] {
        switch self {
        case .newMachines, .machine:
            client.kind.longest == .session ? [.session] : [client.kind.longest, .session]
        case .folder(_, _, onlyOnce: false): [client.kind.longest, .once]
        case .folder, .file, .forward, .destination, .usb, .deleteMachine: [.once]
        }
    }

    // The question itself, the same in the panel, the notification, Permissions, the phone and the terminal.
    public func title(for client: AgentClient, in words: Wording) -> String {
        let agent = client.displayName(in: words)
        switch self {
        case .newMachines: return words("Let \(agent) make virtual machines?")
        case .machine(_, let name, _): return words("Let \(agent) use “\(name)”?")
        case .folder(let path, .from, _):
            return words("Let \(agent) copy files from “\(Self.shownName(path))”?")
        case .folder(let path, .into, _):
            return words("Let \(agent) copy files into “\(Self.shownName(path))”?")
        case .file(let path, .from):
            return words("Let \(agent) copy “\(Self.shownName(path))” from this Mac?")
        case .file(let path, .into):
            return words("Let \(agent) write “\(Self.shownName(path))” on this Mac?")
        case .forward(_, let name, let forwards):
            guard let forward = forwards.first, forwards.count == 1 else {
                return words("Let \(agent) forward \(forwards.count) ports of this Mac to “\(name)”?")
            }
            return words("Let \(agent) forward port \(String(forward.hostPort)) of this Mac to “\(name)”?")
        case .destination(_, let name, let rule, _):
            return words("Let \(agent) connect “\(name)” to \(rule.description)?")
        case .usb(_, let name, let device):
            return words("Let \(agent) attach “\(GuestText.inlineEscaped(device.displayName))” to “\(name)”?")
        case .deleteMachine(_, let name, _): return words("Delete “\(name)”?")
        }
    }

    // What a yes means, below the question.
    public func detail(for client: AgentClient, in words: Wording) -> String {
        switch self {
        case .newMachines: return words("It can use the machines it makes without asking again.")
        case .machine(_, _, let shares) where shares.isEmpty:
            return words("It can see the screen, type, run programs, change files inside, and start or stop it.")
        case .machine(_, _, let shares):
            let folders = words.list(
                shares.map { share in
                    let path = GuestText.inlineEscaped(share.folder.path(percentEncoded: false))
                    return share.readOnly ? words("\(path) (read-only)") : path
                })
            return words(
                """
                It can see the screen, type, run programs, change files inside, and start or stop it. It also reaches \
                the folders of this Mac the machine shares: \(folders).
                """)
        case .folder(let path, _, onlyOnce: true), .file(let path, _): return GuestText.inlineEscaped(path)
        case .folder(let path, _, _):
            return words("\(GuestText.inlineEscaped(path)), for every machine it uses.")
        case .forward(_, _, let forwards):
            let list = words.list(
                forwards.map { forward in
                    let transport = forward.transport == .udp ? " (udp)" : ""
                    let guest =
                        forward.guest == .localhost ? "\(forward.guestPort)" : forward.guest.endpoint(forward.guestPort)
                    return "\(forward.hostPort)\(transport)\u{A0}→\u{A0}\(guest)"
                })
            return words("Programs on this Mac will reach the machine there: \(list).")
        case .destination(_, _, _, let reason): return words("Its reason: “\(Self.shownReason(reason))”")
        case .usb: return words("This Mac can’t use the device until it is detached.")
        case .deleteMachine(_, _, let snapshots):
            let agent = client.displayName(in: words)
            guard snapshots > 0 else {
                return words("\(agent) asks. Its disk is deleted too, and this can’t be undone.")
            }
            return words(
                "\(agent) asks. Its disk and every snapshot (\(snapshots)) are deleted too, and this can’t be undone.")
        }
    }

    static func shownReason(_ reason: String) -> String {
        GuestText.inlineEscaped(reason.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    // The model names the path.
    private static func shownName(_ path: String) -> String {
        let name = URL(filePath: path).lastPathComponent
        return GuestText.inlineEscaped(name.isEmpty ? path : name)
    }
}

public enum ApprovalState: String, Codable, Hashable, Sendable, CaseIterable {
    case pending
    case allowed
    case denied
    // Also when nothing waits for it any more, or what it asks changed.
    case expired

    public var isFinal: Bool { self != .pending }
}

// How a question ended, for those who didn't answer it.
public struct ApprovalClosing: Codable, Hashable, Sendable {
    public enum Reason: String, Codable, Hashable, Sendable, CaseIterable {
        case allowed, denied, expired
        // Nothing waits for it any more, or its machine went.
        case withdrawn
        // Its agent asked the same in other words.
        case replaced
    }

    public var reason: Reason
    public var at: Date
    // The device or browser that answered. Nil for this Mac.
    public var by: DeviceReference?
    // Nil where a grant the person made answered it.
    public var decision: RemoteDecision?
    // Of the signed answer, which the same answer again is known by.
    public var digest: String?

    public init(
        reason: Reason, at: Date, by: DeviceReference? = nil, decision: RemoteDecision? = nil, digest: String? = nil
    ) {
        self.reason = reason
        self.at = at
        self.by = by
        self.decision = decision
        self.digest = digest
    }
}

// One per client and what it asks, whichever of its sessions ask.
public struct ApprovalRequest: Codable, Hashable, Sendable, Identifiable {
    // How long a question waits for the person, and how long a refusal holds without asking again.
    public static let lifetime: TimeInterval = 10 * 60
    public static let refusalHold: TimeInterval = 10 * 60
    // How long a question stays once no call waits for it.
    public static let unattended: TimeInterval = 30

    public var id: ApprovalID
    // In the order questions came or changed, for the app's long poll.
    public var sequence: UInt64
    public var client: AgentClient
    public var subject: ApprovalSubject
    public var createdAt: Date
    public var expiresAt: Date
    public var state: ApprovalState
    // Set with a final state.
    public private(set) var closing: ApprovalClosing?

    public init(
        id: ApprovalID = ApprovalID(), sequence: UInt64, client: AgentClient, subject: ApprovalSubject,
        createdAt: Date, state: ApprovalState = .pending
    ) {
        self.id = id
        self.sequence = sequence
        self.client = client
        self.subject = subject
        self.createdAt = createdAt
        expiresAt = createdAt.addingTimeInterval(Self.lifetime)
        self.state = state
    }

    public mutating func close(_ closing: ApprovalClosing) {
        self.closing = closing
        state =
            switch closing.reason {
            case .allowed: .allowed
            case .denied: .denied
            case .expired, .withdrawn, .replaced: .expired
            }
    }

    public var durations: [GrantDuration] { subject.durations(for: client) }

    public func title(in words: Wording) -> String { subject.title(for: client, in: words) }

    public func detail(in words: Wording) -> String { subject.detail(for: client, in: words) }

    public var ticket: ApprovalTicket {
        ApprovalTicket(id: id, summary: title(in: .english), expiresAt: expiresAt)
    }
}

public enum ApprovalAnswer: Codable, Hashable, Sendable {
    case deny
    case allow(GrantDuration)
}

// What an agent's call gets while the person has not answered.
public struct ApprovalTicket: Codable, Hashable, Sendable {
    public var id: ApprovalID
    // The question, in English.
    public var summary: String
    public var expiresAt: Date

    public init(id: ApprovalID, summary: String, expiresAt: Date) {
        self.id = id
        self.summary = summary
        self.expiresAt = expiresAt
    }
}

extension ApprovalSubject: EncodedCases {
    public enum EncodedCase: String, Codable, CaseIterable, Hashable, Sendable {
        case newMachines, machine, folder, file, forward, destination, usb, deleteMachine
    }

    public var encodedCase: EncodedCase {
        switch self {
        case .newMachines: .newMachines
        case .machine: .machine
        case .folder: .folder
        case .file: .file
        case .forward: .forward
        case .destination: .destination
        case .usb: .usb
        case .deleteMachine: .deleteMachine
        }
    }

    public init(from decoder: any Decoder) throws {
        let coded = try CaseDecoder<EncodedCase>(decoder)
        switch coded.name {
        case .newMachines: self = .newMachines
        case .machine:
            self = .machine(try coded.value("id"), name: try coded.value("name"), shares: try coded.value("shares"))
        case .folder:
            self = .folder(
                path: try coded.value("path"), access: try coded.value("access"), onlyOnce: try coded.value("onlyOnce"))
        case .file: self = .file(path: try coded.value("path"), access: try coded.value("access"))
        case .forward:
            self = .forward(
                try coded.value("id"), name: try coded.value("name"), forwards: try coded.value("forwards"))
        case .destination:
            self = .destination(
                try coded.value("id"), name: try coded.value("name"), rule: try coded.value("rule"),
                reason: try coded.value("reason"))
        case .usb: self = .usb(try coded.value("id"), name: try coded.value("name"), device: try coded.value("device"))
        case .deleteMachine:
            self = .deleteMachine(
                try coded.value("id"), name: try coded.value("name"), snapshots: try coded.value("snapshots"))
        }
    }

    public func encode(to encoder: any Encoder) throws {
        guard self != .newMachines else { return try CaseEncoder.name(encodedCase, to: encoder) }
        var values = CaseEncoder.values(encodedCase, to: encoder)
        try values.encodeIfPresent(machine, "id")
        try values.encodeIfPresent(machineName, "name")
        switch self {
        case .newMachines: break
        case .machine(_, _, let shares): try values.encode(shares, "shares")
        case .folder(let path, let access, let onlyOnce):
            try values.encode(path, "path")
            try values.encode(access, "access")
            try values.encode(onlyOnce, "onlyOnce")
        case .file(let path, let access):
            try values.encode(path, "path")
            try values.encode(access, "access")
        case .forward(_, _, let forwards): try values.encode(forwards, "forwards")
        case .destination(_, _, let rule, let reason):
            try values.encode(rule, "rule")
            try values.encode(reason, "reason")
        case .usb(_, _, let device): try values.encode(device, "device")
        case .deleteMachine(_, _, let snapshots): try values.encode(snapshots, "snapshots")
        }
    }
}
