import Foundation

public enum SettingsPane: String, SettingsIndexPane {
    public static let storageKey = "SettingsPane"

    case general, account, agents, commandLine, remote, roaming, storage, updates, privacy

    public var title: LocalizedStringResource {
        switch self {
        case .general: LocalizedStringResource("General", bundle: Self.bundle)
        case .account: LocalizedStringResource("Account", bundle: Self.bundle)
        case .agents: LocalizedStringResource("Agents", bundle: Self.bundle)
        case .commandLine: LocalizedStringResource("Command Line", bundle: Self.bundle)
        case .remote: LocalizedStringResource("Remote", bundle: Self.bundle)
        case .roaming: LocalizedStringResource("Roaming", bundle: Self.bundle)
        case .storage: LocalizedStringResource("Storage", bundle: Self.bundle)
        case .updates: LocalizedStringResource("Updates", bundle: Self.bundle)
        case .privacy: LocalizedStringResource("Privacy", bundle: Self.bundle)
        }
    }

    public var symbolName: String {
        switch self {
        case .general: "gearshape"
        case .account: "person.crop.circle"
        case .agents: "person.badge.key"
        case .commandLine: "terminal"
        case .remote: "network"
        case .roaming: "arrow.left.arrow.right"
        case .storage: "internaldrive"
        case .updates: "arrow.down.circle"
        case .privacy: "hand.raised"
        }
    }

    public init(stored value: String?) {
        self = value.flatMap(Self.init(rawValue:)) ?? .general
    }

    private static var bundle: LocalizedStringResource.BundleDescription {
        .atURL(Bundle.module.bundleURL)
    }
}
