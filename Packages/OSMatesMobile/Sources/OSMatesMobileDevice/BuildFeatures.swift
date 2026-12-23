import Foundation

// What a build got from its signing. An app that calls CloudKit without the entitlement is ended by the system, and iOS
// has no public way to read the entitlements, so the build writes it into Info.plist (ADR-0274).
public struct BuildFeatures: Hashable, Sendable {
    static let containerKey = "OSMatesCloudContainer"

    // Nil in a build without iCloud.
    public var cloudContainer: String?
    // The folder and the keychain items the notification extension reads too. The extension comes with iCloud only.
    public var appGroup: String?

    public init(_ info: [String: Any]?) {
        guard let container = info?[Self.containerKey] as? String, !container.isEmpty else { return }
        cloudContainer = container
        appGroup = "group.com.osmates.OSMates"
    }

    public static var current: BuildFeatures { BuildFeatures(Bundle.main.infoDictionary) }

    public func folder() throws -> URL {
        if let appGroup, let url = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroup) {
            return url
        }
        return try FileManager.default.url(
            for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
    }
}
