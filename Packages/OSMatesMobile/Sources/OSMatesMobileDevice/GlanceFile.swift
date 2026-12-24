import Foundation
import OSMatesMobileApplication
import OSMatesMobileDomain

public actor GlanceFile: GlanceStore {
    private let file: KeptFile<Glance>

    public init(folder: URL) { file = KeptFile(url: folder.appending(path: "Glance.json")) }

    public func load() throws -> Glance { try file.load() ?? Glance() }
    public func save(_ glance: Glance) throws { try file.save(glance) }

    // One question came or is over, and nothing else is known anew.
    public func change(_ body: @Sendable (inout Glance) -> Void) throws {
        var glance = try load()
        body(&glance)
        try save(glance)
    }
}
