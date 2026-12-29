public struct Setting<Value: Hashable & Sendable>: Hashable, Sendable {
    public enum Editing: Hashable, Sendable { case anyTime, whileOff, onMac }

    public var value: Value
    public var editing: Editing
    public var isEditable: Bool
    // Why not now.
    public var problem: MacProblem?

    public init(
        _ value: Value, editing: Editing = .anyTime, isEditable: Bool = true, problem: MacProblem? = nil
    ) {
        self.value = value
        self.editing = editing
        self.isEditable = isEditable
        self.problem = problem
    }
}

public struct Choice: Hashable, Sendable, Identifiable {
    public enum Kind: Hashable, Sendable {
        case sharedWithMac, vpnCompatible, network, hostOnlyNetwork
        case everything, allowedSites, nothing
        case other
    }

    public var id: String
    public var kind: Kind
    // A network's own, or the Mac's words for a kind this version doesn't know.
    public var name: String

    public init(_ id: String, _ kind: Kind, name: String) {
        self.id = id
        self.kind = kind
        self.name = name
    }
}

public struct ChoiceSetting: Hashable, Sendable {
    public var setting: Setting<String>
    public var choices: [Choice]

    public init(_ setting: Setting<String>, choices: [Choice]) {
        self.setting = setting
        self.choices = choices
    }
}

public struct NumberSetting: Hashable, Sendable {
    public var setting: Setting<Int64>
    public var range: NumberRange

    public init(_ setting: Setting<Int64>, range: NumberRange) {
        self.setting = setting
        self.range = range
    }
}

// One that the machine doesn't have is nil.
public struct MachineSettings: Hashable, Sendable {
    // Of what was read. The Mac refuses a change of anything older.
    public var tag: String
    public var name: Setting<String>
    public var startsAtLogin: Setting<Bool>?
    public var cpuCount: NumberSetting?
    public var memoryBytes: NumberSetting?
    public var diskBytes: NumberSetting?
    public var displayCount: NumberSetting?
    public var network: ChoiceSetting?
    public var internetAccess: ChoiceSetting?
    public var sound: Setting<Bool>?

    public init(tag: String, name: Setting<String>) {
        self.tag = tag
        self.name = name
    }
}

// A nil one stays as it is.
public struct SettingsChange: Hashable, Sendable {
    public var name: String?
    public var startsAtLogin: Bool?
    public var cpuCount: Int?
    public var memoryBytes: Int64?
    public var displayCount: Int?
    public var sound: Bool?

    public init(
        name: String? = nil, startsAtLogin: Bool? = nil, cpuCount: Int? = nil, memoryBytes: Int64? = nil,
        displayCount: Int? = nil, sound: Bool? = nil
    ) {
        self.name = name
        self.startsAtLogin = startsAtLogin
        self.cpuCount = cpuCount
        self.memoryBytes = memoryBytes
        self.displayCount = displayCount
        self.sound = sound
    }

    public var isEmpty: Bool { self == SettingsChange() }

    // The later one wins.
    public func followed(by later: SettingsChange) -> SettingsChange {
        SettingsChange(
            name: later.name ?? name, startsAtLogin: later.startsAtLogin ?? startsAtLogin,
            cpuCount: later.cpuCount ?? cpuCount, memoryBytes: later.memoryBytes ?? memoryBytes,
            displayCount: later.displayCount ?? displayCount, sound: later.sound ?? sound)
    }
}

extension MachineSettings {
    // As it will be once the Mac takes the change.
    public func with(_ change: SettingsChange) -> MachineSettings {
        var settings = self
        if let name = change.name { settings.name.value = name }
        if let starts = change.startsAtLogin { settings.startsAtLogin?.value = starts }
        if let count = change.cpuCount { settings.cpuCount?.setting.value = Int64(count) }
        if let bytes = change.memoryBytes { settings.memoryBytes?.setting.value = bytes }
        if let count = change.displayCount { settings.displayCount?.setting.value = Int64(count) }
        if let sound = change.sound { settings.sound?.value = sound }
        return settings
    }
}

public struct NetworkChange: Hashable, Sendable {
    public var network: String?
    public var internetAccess: String?

    public init(network: String? = nil, internetAccess: String? = nil) {
        self.network = network
        self.internetAccess = internetAccess
    }
}
