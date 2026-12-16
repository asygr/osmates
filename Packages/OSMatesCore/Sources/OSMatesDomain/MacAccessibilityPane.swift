import Foundation

// Where System Settings > Privacy & Security lists the apps allowed to control a Mac (ADR-0081): macOS 27 renamed
// Accessibility to Device Control and Data Access, and 27.3 split it, leaving only assistive apps under Accessibility.
public enum MacAccessibilityPane: String, Codable, Hashable, Sendable {
    case accessibility = "Accessibility"
    case deviceControlAndDataAccess = "Device Control and Data Access"
    case systemAndAppProtectionOverride = "System & App Protection Override"

    public init(version: MacOSVersion) {
        self =
            if version >= MacOSVersion(27, 3) {
                .systemAndAppProtectionOverride
            } else if version >= MacOSVersion(27) {
                .deviceControlAndDataAccess
            } else {
                .accessibility
            }
    }

    // From the system the guest agent names, "macOS 27.2"; nil for any other.
    public init?(operatingSystem: String) {
        guard let version = MacOSVersion(operatingSystem: operatingSystem) else { return nil }
        self.init(version: version)
    }

    public init?(guest: GuestInfo) {
        self.init(operatingSystem: guest.operatingSystem)
    }

    // This Mac's, for OSMates' own trust on the Mac (ADR-0221).
    public init(host: HostMacOS) {
        self.init(version: host.version)
    }

    public var path: String {
        "System Settings > Privacy & Security > \(rawValue)"
    }

    // When the guest's version is not known.
    private static let anyPath =
        "System Settings > Privacy & Security > \(systemAndAppProtectionOverride.rawValue) "
        + "(\(deviceControlAndDataAccess.rawValue) in macOS 27 to 27.2, \(accessibility.rawValue) before)"

    public static func path(of pane: MacAccessibilityPane?) -> String {
        pane?.path ?? anyPath
    }
}
