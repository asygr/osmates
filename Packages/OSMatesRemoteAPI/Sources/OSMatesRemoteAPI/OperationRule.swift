// Who may call an operation and what it takes, from the document's x-risk, x-callers, x-repeat and x-audited.
public struct OperationRule: Sendable, Hashable {
    public enum Risk: Sendable {
        case none
        case confirm
    }

    public enum Caller: Sendable, Hashable {
        case anyone
        case device
        case mac
        case watch
        case browser
    }

    public var risk: Risk
    public var callers: Set<Caller>
    public var isRepeatSafe: Bool
    // The Mac's audit trail has it.
    public var isAudited: Bool

    public init(risk: Risk, callers: Set<Caller>, isRepeatSafe: Bool, isAudited: Bool = true) {
        self.risk = risk
        self.callers = callers
        self.isRepeatSafe = isRepeatSafe
        self.isAudited = isAudited
    }

    // A paired Mac may do what any device may.
    public func allows(_ caller: Caller) -> Bool {
        callers.contains(caller) || (caller == .mac && callers.contains(.device))
    }
}
