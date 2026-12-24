import Foundation

// What a build got from its signing. An app that calls CloudKit without the entitlement is ended by the system, and iOS
// has no public way to read the entitlements, so the build writes it into Info.plist (ADR-0274).
public struct BuildFeatures: Hashable, Sendable {
    static let containerKey = "OSMatesCloudContainer"
    static let groupKey = "OSMatesAppGroup"

    // Nil in a build without iCloud.
    public var cloudContainer: String?
    // Whose folder and keychain items the app's extensions read too. Nil in a build whose signing allows no group.
    public var appGroup: String?

    public init(_ info: [String: Any]?) {
        func value(_ key: String) -> String? { (info?[key] as? String).flatMap { $0.isEmpty ? nil : $0 } }
        cloudContainer = value(Self.containerKey)
        appGroup = value(Self.groupKey)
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
