// How a document a guest printed ended (ADR-0293).
public enum PrintJobEnding: String, Codable, Hashable, Sendable, CaseIterable {
    // Handed to the Mac's print system.
    case printed
    case saved
    // By the person, in the print panel.
    case cancelled
    // In the guest, or with the machine or the setting.
    case withdrawn
    case failed

    public var spoken: String {
        switch self {
        case .printed: "went to the Mac's print system"
        case .saved: "was saved from the print panel"
        case .cancelled: "was cancelled in the print panel"
        case .withdrawn: "was taken back by the machine"
        case .failed: "was not printed"
        }
    }
}

public enum PrintJobOutcome: Hashable, Sendable {
    case printed
    case saved
    case cancelled
    case withdrawn
    case failed(String)

    public var ending: PrintJobEnding {
        switch self {
        case .printed: .printed
        case .saved: .saved
        case .cancelled: .cancelled
        case .withdrawn: .withdrawn
        case .failed: .failed
        }
    }

    public var reason: String? {
        if case .failed(let reason) = self { reason } else { nil }
    }
}
