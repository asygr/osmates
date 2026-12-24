public struct NumberRange: Hashable, Sendable {
    public var minimum: Int64
    public var maximum: Int64
    public var step: Int64
    public var usual: Int64

    public init(minimum: Int64, maximum: Int64, step: Int64 = 1, usual: Int64) {
        self.minimum = minimum
        self.maximum = max(minimum, maximum)
        self.step = max(1, step)
        self.usual = usual
    }

    private static let mostChoices = 16

    // Few enough for a menu: each step, or doubling, with `value` among them.
    public func choices(with value: Int64) -> [Int64] {
        var choices: [Int64] = []
        if (maximum - minimum) / step < Int64(Self.mostChoices) {
            choices = Array(stride(from: minimum, through: maximum, by: Int64.Stride(step)))
        } else {
            var next = minimum
            while next < maximum {
                choices.append(next)
                let (doubled, isTooLarge) = (next - next % step).multipliedReportingOverflow(by: 2)
                next = isTooLarge ? maximum : max(next + step, doubled)
            }
            choices.append(maximum)
        }
        return Set(choices + [usual, value]).filter { $0 == value || ($0 >= minimum && $0 <= maximum) }.sorted()
    }
}

// What a new machine can be made from.
public struct CatalogSystem: Hashable, Sendable, Identifiable {
    public enum Password: Hashable, Sendable { case notAsked, optional, required }

    public var id: String
    public var title: String
    public var system: GuestSystem
    // The template's machine, which is cloned.
    public var templateID: String?
    public var isTemplate: Bool
    public var isAvailable: Bool
    public var problem: MacProblem?
    public var password: Password
    public var takesUserName: Bool
    public var cpuCount: NumberRange?
    public var memoryBytes: NumberRange?
    public var diskBytes: NumberRange?

    public init(
        id: String, title: String, system: GuestSystem = .other, templateID: String? = nil, isTemplate: Bool = false,
        isAvailable: Bool = true, problem: MacProblem? = nil, password: Password = .notAsked,
        takesUserName: Bool = false, cpuCount: NumberRange? = nil, memoryBytes: NumberRange? = nil,
        diskBytes: NumberRange? = nil
    ) {
        self.id = id
        self.title = title
        self.system = system
        self.templateID = templateID
        self.isTemplate = isTemplate
        self.isAvailable = isAvailable
        self.problem = problem
        self.password = password
        self.takesUserName = takesUserName
        self.cpuCount = cpuCount
        self.memoryBytes = memoryBytes
        self.diskBytes = diskBytes
    }
}

public struct SpaceEstimate: Hashable, Sendable {
    public var neededBytes: Int64
    public var availableBytes: Int64
    public var downloadBytes: Int64

    public init(neededBytes: Int64, availableBytes: Int64, downloadBytes: Int64) {
        self.neededBytes = neededBytes
        self.availableBytes = availableBytes
        self.downloadBytes = downloadBytes
    }
}

public struct NewMachine: Hashable, Sendable {
    public var systemID: String
    public var name: String
    public var cpuCount: Int?
    public var memoryBytes: Int64?
    public var diskBytes: Int64?
    public var userName: String?
    public var password: String?

    public init(
        systemID: String, name: String, cpuCount: Int? = nil, memoryBytes: Int64? = nil, diskBytes: Int64? = nil,
        userName: String? = nil, password: String? = nil
    ) {
        self.systemID = systemID
        self.name = name
        self.cpuCount = cpuCount
        self.memoryBytes = memoryBytes
        self.diskBytes = diskBytes
        self.userName = userName
        self.password = password
    }
}

extension NewMachine: CustomStringConvertible, CustomReflectable {
    // Without the password, wherever it is printed.
    public var description: String { "NewMachine(\(systemID), \(name))" }
    public var customMirror: Mirror { Mirror(self, children: ["systemID": systemID, "name": name]) }
}
