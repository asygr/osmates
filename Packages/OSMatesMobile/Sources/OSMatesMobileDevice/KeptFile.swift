import Foundation

// A small JSON file that stays out of backups: on another device the keys that go with it are missing.
struct KeptFile<Content: Codable> {
    let url: URL

    // Nil when there is none.
    func load() throws -> Content? {
        do {
            return try JSONDecoder().decode(Content.self, from: Data(contentsOf: url))
        } catch CocoaError.fileReadNoSuchFile {
            return nil
        }
    }

    func save(_ content: Content) throws {
        let folder = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        #if os(macOS)
            let options = Data.WritingOptions.atomic
        #else
            // Read again in the background, after the first unlock.
            let options: Data.WritingOptions = [.atomic, .completeFileProtectionUntilFirstUserAuthentication]
        #endif
        try JSONEncoder().encode(content).write(to: url, options: options)
        // An atomic write makes a new file each time, without the old one's attributes.
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var file = url
        try file.setResourceValues(values)
    }
}
