import Foundation

// What Machine Settings, `vm info` and `vm_info` say a library machine reaches past its disks (ADR-0243).
public struct MachineReach: Codable, Hashable, Sendable {
    public struct Share: Codable, Hashable, Sendable {
        public var name: String
        public var readOnly: Bool

        public init(name: String, readOnly: Bool) {
            self.name = name
            self.readOnly = readOnly
        }
    }

    public struct Network: Codable, Hashable, Sendable {
        public var mode: EgressMode
        // The rules an allowlist lets out by, presets counting once each.
        public var rules: Int

        public init(mode: EgressMode, rules: Int) {
            self.mode = mode
            self.rules = rules
        }

        public init(_ policy: EgressPolicy) {
            self.init(mode: policy.mode, rules: policy.mode == .allowlist ? policy.rules.count : 0)
        }
    }

    public struct Agent: Codable, Hashable, Sendable {
        public var client: String
        public var viewOnly: Bool

        public init(client: String, viewOnly: Bool = false) {
            self.client = client
            self.viewOnly = viewOnly
        }
    }

    public var shares: [Share]
    // Nil on a guest that shares no clipboard with the Mac.
    public var clipboard: ClipboardSharing?
    // Nil on a guest that takes no file dragged across its window.
    public var dragAndDrop: Bool?
    // Nil on a machine that can't print to the Mac's printers (ADR-0293).
    public var macPrinter: Bool?
    public var network: Network
    public var credentials: [String]
    public var usbDevices: [USBDeviceKey]
    public var forwards: [PortForward]
    // Nil where the reader may not see other clients' grants: an agent's session (ADR-0077 point 11).
    public var agents: [Agent]?

    public init(
        shares: [Share] = [], clipboard: ClipboardSharing? = nil, dragAndDrop: Bool? = nil,
        macPrinter: Bool? = nil, network: Network = Network(mode: .open, rules: 0), credentials: [String] = [],
        usbDevices: [USBDeviceKey] = [],
        forwards: [PortForward] = [], agents: [Agent]? = []
    ) {
        self.shares = shares
        self.clipboard = clipboard
        self.dragAndDrop = dragAndDrop
        self.macPrinter = macPrinter
        self.network = network
        self.credentials = credentials
        self.usbDevices = usbDevices
        self.forwards = forwards
        self.agents = agents
    }

    public init(
        _ machine: some ConfigurableMachine, usbDevices: [USBDeviceKey]?, credentials: [String], agents: [Agent]?
    ) {
        let system = machine.operatingSystem
        self.init(
            shares: machine.shares.map { Share(name: $0.name, readOnly: $0.readOnly) },
            clipboard: ClipboardSharing.sharesWithTheMac(system) ? machine.clipboard : nil,
            dragAndDrop: DragAndDrop.takesFiles(system) ? machine.dragAndDrop != false : nil,
            macPrinter: machine.takesMacPrinter ? machine.macPrinter == true : nil,
            network: Network(machine.egress ?? .open),
            credentials: credentials, usbDevices: usbDevices ?? [], forwards: machine.forwards ?? [], agents: agents)
    }

    // A run has what it was given, which an organization's keys make less than the machine's settings (ADR-0195).
    public mutating func take(shares served: [ShareStatus]?, clipboard run: ClipboardStatus?, egress: EgressStatus?) {
        if let served { shares = served.map { Share(name: $0.share.name, readOnly: $0.share.readOnly) } }
        if clipboard != nil, let run { clipboard = run.sharing }
        if let egress, egress.run != nil { network = Network(egress.policy) }
    }

    // Nothing crosses the machine's boundary but what its network access lets out: what an isolation leaves.
    public var isIsolated: Bool {
        shares.isEmpty && (clipboard ?? .off) == .off && dragAndDrop != true && macPrinter != true
            && usbDevices.isEmpty && forwards.isEmpty && network.mode != .open
    }

    // And its network blocked, with no credential granted.
    public var reachesNothing: Bool {
        isIsolated && network.mode == .blocked && credentials.isEmpty
    }
}

// What `osmates vm isolate` and the Machine menu's Isolate… cut, each part apart (ADR-0243).
public enum IsolationPart: String, Codable, Hashable, Sendable, CaseIterable {
    case shares, clipboard, dragAndDrop, macPrinter, usbDevices, forwards, network
}

// How an isolation leaves the network: blocked, or the allowlist the machine has kept as it is.
public enum IsolationNetwork: String, Codable, Hashable, Sendable, CaseIterable {
    case blocked
    case keepAllowlist = "keep-allowlist"
}

// What an isolation did to each part: cut now, cut once OSMates restarts the machine, or left as it was with why.
public struct IsolationReport: Codable, Hashable, Sendable {
    public struct Failure: Codable, Hashable, Sendable {
        public var part: IsolationPart
        public var reason: FailureReason

        public init(part: IsolationPart, reason: FailureReason) {
            self.part = part
            self.reason = reason
        }

        private enum CodingKeys: String, CodingKey {
            case part, reason
        }

        public init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            self.init(
                part: try container.decode(IsolationPart.self, forKey: .part),
                reason: PublishedJSON.reads(decoder)
                    ? FailureReason(try container.decode(String.self, forKey: .reason))
                    : try container.decode(FailureReason.self, forKey: .reason))
        }

        // The API's JSON has the reason in English, without its cause (ADR-0275).
        public func encode(to encoder: any Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(part, forKey: .part)
            if PublishedJSON.writes(encoder) {
                try container.encode(reason.description, forKey: .reason)
            } else {
                try container.encode(reason, forKey: .reason)
            }
        }
    }

    public var machine: String
    public var cut: [IsolationPart]
    public var restartNeeded: [IsolationPart]
    public var failed: [Failure]
    public var reach: MachineReach

    public init(
        machine: String, cut: [IsolationPart] = [], restartNeeded: [IsolationPart] = [], failed: [Failure] = [],
        reach: MachineReach
    ) {
        self.machine = machine
        self.cut = cut
        self.restartNeeded = restartNeeded
        self.failed = failed
        self.reach = reach
    }
}

// The parts an isolation left on, as the failure the library and the window show (ADR-0243).
public struct IsolationLeftOn: Error, Codable, Hashable, Sendable, Worded {
    public var parts: [IsolationReport.Failure]

    public init(_ parts: [IsolationReport.Failure]) {
        self.parts = parts
    }

    public func description(in words: Wording) -> String {
        parts.map { left in
            let reason = words.reason(left.reason)
            return switch left.part {
            case .shares: words("Shared folders stayed on: \(reason)")
            case .clipboard: words("The clipboard stayed on: \(reason)")
            case .dragAndDrop: words("Drag and drop stayed on: \(reason)")
            case .macPrinter: words("Printing to this Mac’s printers stayed on: \(reason)")
            case .usbDevices: words("USB devices stayed on: \(reason)")
            case .forwards: words("Port forwards stayed on: \(reason)")
            case .network: words("The network stayed on: \(reason)")
            }
        }
        .joined(separator: "\n")
    }
}

public enum IsolationError: Error, Hashable, Sendable, Worded {
    case noAllowlist(machine: String, mode: EgressMode)

    public func description(in words: Wording) -> String {
        switch self {
        case .noAllowlist(let machine, let mode):
            words(
                """
                \(machine)'s network access is \(mode.rawValue), not an allowlist to keep; isolate it with its network \
                blocked, or limit it to allowed destinations first.
                """)
        }
    }
}
