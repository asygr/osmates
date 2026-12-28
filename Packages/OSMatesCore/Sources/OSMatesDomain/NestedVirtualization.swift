import Foundation

// A machine that runs its own hypervisor: EL2 on OSMates' engine, Virtualization.framework's nested mode for Linux.
// Apple offers it from the M3 chip on and never for macOS guests (ADR-0205).
public enum NestedVirtualizationError: Error, Codable, Hashable, Sendable, Worded {
    case notOnMacOS
    case notOnFreeBSD
    case notOnAndroid
    case notOnThisMac

    static func notOn(_ system: GuestOperatingSystem?) -> NestedVirtualizationError {
        switch system {
        case .freeBSD: .notOnFreeBSD
        case .android: .notOnAndroid
        default: .notOnMacOS
        }
    }

    public func description(in words: Wording) -> String {
        switch self {
        case .notOnMacOS:
            words("Apple offers no nested virtualization for macOS machines.")
        case .notOnFreeBSD:
            words("OSMates offers no nested virtualization for FreeBSD machines.")
        case .notOnAndroid:
            words("OSMates offers no nested virtualization for Android machines.")
        case .notOnThisMac:
            words("This Mac doesn't offer nested virtualization, which needs an M3 chip or later.")
        }
    }
}

extension VirtualMachineEngineKind {
    public func takesNestedVirtualization(_ system: GuestOperatingSystem?) -> Bool {
        has(.nestedVirtualization, for: system)
    }
}
