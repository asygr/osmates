import CryptoKit
import Foundation

public struct ServedEditing: Codable, Hashable, Sendable {
    public enum Changes: String, Codable, Hashable, Sendable, CaseIterable {
        case anyTime, whileOff, onMac
    }

    public var changes: Changes
    public var problem: ServedProblem?

    public init(_ changes: Changes, _ problem: ServedProblem? = nil) {
        self.changes = changes
        self.problem = problem
    }
}

// A machine's settings with what each may become. One the machine doesn't have is nil.
public struct ServedSettings: Codable, Hashable, Sendable {
    public struct Text: Codable, Hashable, Sendable {
        public var value: String
        public var editing: ServedEditing

        public init(_ value: String, _ editing: ServedEditing) {
            self.value = value
            self.editing = editing
        }
    }

    public struct Switch: Codable, Hashable, Sendable {
        public var isOn: Bool
        public var editing: ServedEditing

        public init(_ isOn: Bool, _ editing: ServedEditing) {
            self.isOn = isOn
            self.editing = editing
        }
    }

    public struct Number: Codable, Hashable, Sendable {
        public var value: UInt64
        public var range: ServedRange
        public var editing: ServedEditing

        public init(_ value: UInt64, _ range: ServedRange, _ editing: ServedEditing) {
            self.value = value
            self.range = range
            self.editing = editing
        }
    }

    public struct Choice: Codable, Hashable, Sendable {
        public struct Option: Codable, Hashable, Sendable {
            public enum Kind: String, Codable, Hashable, Sendable, CaseIterable {
                case sharedWithMac, vpnCompatible, network, hostOnlyNetwork
                case everything, allowedSites, nothing
            }

            public var value: String
            public var kind: Kind
            // A network's own.
            public var name: String?
            public var title: String

            public init(_ value: String, _ kind: Kind, name: String? = nil, title: String) {
                self.value = value
                self.kind = kind
                self.name = name
                self.title = title
            }
        }

        public var value: String
        public var options: [Option]
        public var editing: ServedEditing

        public init(_ value: String, _ options: [Option], _ editing: ServedEditing) {
            self.value = value
            self.options = options
            self.editing = editing
        }
    }

    public var name: Text
    public var startsAtLogin: Switch?
    public var cpuCount: Number?
    public var memorySize: Number?
    public var diskSize: Number?
    public var displayCount: Number?
    public var network: Choice?
    public var internetAccess: Choice?
    public var sound: Switch?

    public init(
        name: Text, startsAtLogin: Switch? = nil, cpuCount: Number? = nil, memorySize: Number? = nil,
        diskSize: Number? = nil, displayCount: Number? = nil, network: Choice? = nil, internetAccess: Choice? = nil,
        sound: Switch? = nil
    ) {
        self.name = name
        self.startsAtLogin = startsAtLogin
        self.cpuCount = cpuCount
        self.memorySize = memorySize
        self.diskSize = diskSize
        self.displayCount = displayCount
        self.network = network
        self.internetAccess = internetAccess
        self.sound = sound
    }

    // Of the values alone: a machine that starts or stops changes nothing the person edits.
    public var tag: String {
        let values: [String] = [
            name.value, startsAtLogin.map { "\($0.isOn)" } ?? "", cpuCount.map { "\($0.value)" } ?? "",
            memorySize.map { "\($0.value)" } ?? "", diskSize.map { "\($0.value)" } ?? "",
            displayCount.map { "\($0.value)" } ?? "", network?.value ?? "", internetAccess?.value ?? "",
            sound.map { "\($0.isOn)" } ?? "",
        ]
        let digest = SHA256.hash(data: Data(values.joined(separator: "\u{0}").utf8))
        return "\"\(Base64URL.encode(Data(digest.prefix(12))))\""
    }
}

public struct ServedSettingsPatch: Codable, Hashable, Sendable {
    public var name: String?
    public var startsAtLogin: Bool?
    public var cpuCount: Int?
    public var memorySize: UInt64?
    public var displayCount: Int?
    public var sound: Bool?

    public init(
        name: String? = nil, startsAtLogin: Bool? = nil, cpuCount: Int? = nil, memorySize: UInt64? = nil,
        displayCount: Int? = nil, sound: Bool? = nil
    ) {
        self.name = name
        self.startsAtLogin = startsAtLogin
        self.cpuCount = cpuCount
        self.memorySize = memorySize
        self.displayCount = displayCount
        self.sound = sound
    }

    public var isEmpty: Bool { self == ServedSettingsPatch() }
}
