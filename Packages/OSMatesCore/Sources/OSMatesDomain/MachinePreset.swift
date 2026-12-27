// Settings a clone takes together (ADR-0082 point 12). The agent sandbox is a throwaway machine an agent works in,
// with no way to the Mac's files but its workspace, no drag and drop either (ADR-0243), whose agents' sessions are
// recorded (ADR-0101) and whose sound the Mac does not play (ADR-0099). Its network is never open and leaves out this
// Mac and local networks, and its guest keeps its screen on and unlocked (SandboxScreen).
public enum MachinePreset: String, Codable, Hashable, Sendable, CaseIterable {
    case agentSandbox = "agent-sandbox"

    public func apply(to request: CloneRequest) -> CloneRequest {
        var request = request
        switch self {
        case .agentSandbox:
            request.isEphemeral = true
            request.shares = []
            request.clipboard = .off
            request.recording = .on
            request.muted = true
        }
        request.preset = self
        return request
    }

    // An agent sandbox starts with no credential of the person's, even one granted for clones (ADR-0160).
    public var keepsCredentialGrants: Bool {
        switch self {
        case .agentSandbox: false
        }
    }

    public var takesDragAndDrop: Bool {
        switch self {
        case .agentSandbox: false
        }
    }

    // An open source gives the shipped presets; a limited one keeps its mode and its rules but those that reach this Mac
    // or an address no Internet host has, so its names resolve to nothing local either (ADR-0086 decision 12).
    public func egress(from source: EgressPolicy) -> SandboxEgress {
        switch self {
        case .agentSandbox:
            guard source.mode != .open else {
                return SandboxEgress(
                    policy: EgressPolicy(
                        mode: .allowlist, rules: EgressPreset.allCases.map { EgressRule.preset($0) }),
                    leftOut: [])
            }
            let leftOut = source.rules.filter(Self.reachesLocally)
            return SandboxEgress(
                policy: EgressPolicy(mode: source.mode, rules: source.rules.filter { !leftOut.contains($0) }),
                leftOut: leftOut)
        }
    }

    // The policy the clone gets: one the request names, which the person chose, or the source's as above.
    public func egress(from source: EgressPolicy, requested: EgressPolicy?) throws(SandboxRefusal) -> EgressPolicy {
        guard let requested else { return egress(from: source).policy }
        guard requested.mode != .open else { throw .openNetwork }
        return requested
    }

    // What would open a sandbox to the Mac: a clipboard, drag and drop, a share, the printers or an open network, whoever
    // asks.
    public func refusal(of change: MachineSettingChange, policy: EgressPolicy) -> SandboxRefusal? {
        switch change {
        case .clipboard(let sharing) where sharing != .off: .clipboard
        case .dragAndDrop(true): .dragAndDrop
        case .macPrinter(true): .macPrinter
        case .share: .share
        case .egress(let edit) where edit.applied(to: policy).mode == .open: .openNetwork
        default: nil
        }
    }

    static func reachesLocally(_ rule: EgressRule) -> Bool {
        switch rule.destination {
        case .host: true
        case .addresses(let range): IPRange.local.contains { $0.overlaps(range) }
        case .name, .preset: false
        }
    }
}

public struct SandboxEgress: Hashable, Sendable {
    public var policy: EgressPolicy
    // The source's rules the sandbox does not take, which the person can add back.
    public var leftOut: [EgressRule]

    public init(policy: EgressPolicy, leftOut: [EgressRule]) {
        self.policy = policy
        self.leftOut = leftOut
    }
}

// What an agent sandbox never takes.
public enum SandboxRefusal: String, Codable, Hashable, Sendable, CaseIterable, Error, Worded {
    case clipboard
    case dragAndDrop
    case macPrinter
    case share
    case openNetwork

    // What the refused change is, as an agent's session and a snapshot's name give it.
    public func description(in words: Wording) -> String {
        switch self {
        case .clipboard: words("shares the clipboard with this Mac")
        case .dragAndDrop: words("takes files dragged to or from this Mac")
        case .macPrinter: words("prints to this Mac’s printers")
        case .share: words("takes a shared folder of this Mac")
        case .openNetwork: words("has open network access")
        }
    }

    public func sentence(of machine: String, in words: Wording = .english) -> String {
        switch self {
        case .clipboard: words("\(machine) is an agent sandbox, which never shares the clipboard with this Mac.")
        case .dragAndDrop: words("\(machine) is an agent sandbox, which never takes files dragged to or from this Mac.")
        case .macPrinter: words("\(machine) is an agent sandbox, which never prints to this Mac’s printers.")
        case .share: words("\(machine) is an agent sandbox, which never takes a shared folder of this Mac.")
        case .openNetwork: words("\(machine) is an agent sandbox, which never has open network access.")
        }
    }
}

extension EgressRule {
    static func preset(_ preset: EgressPreset) -> EgressRule {
        guard let rule = try? EgressRule(transport: nil, destination: .preset(preset)) else {
            preconditionFailure("preset:\(preset.rawValue) is a rule")
        }
        return rule
    }
}

extension IPRange {
    // Addresses no Internet host has, and the prefixes that carry IPv4 in IPv6, which the filter judges as that IPv4.
    static let local = notGloballyReachable + [nat64, mapped, sixToFour]

    // Either holds the other's first address.
    func overlaps(_ other: IPRange) -> Bool {
        contains(other.address) || other.contains(address)
    }
}
