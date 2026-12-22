import Foundation
import OSMatesMobileApplication
import OSMatesMobileDomain

// The paired Macs in one file. It stays out of backups: on another device the keys that go with it are missing.
public actor MacFile: MacStore {
    private let url: URL

    public init(folder: URL) {
        url = folder.appending(path: "Macs.json")
    }

    public func load() throws -> [PairedMac] {
        do {
            return try JSONDecoder().decode([PairedMac].self, from: Data(contentsOf: url))
        } catch CocoaError.fileReadNoSuchFile {
            return []
        }
    }

    public func save(_ macs: [PairedMac]) throws {
        let folder = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        #if os(macOS)
            let options = Data.WritingOptions.atomic
        #else
            // Read again in the background, after the first unlock.
            let options: Data.WritingOptions = [.atomic, .completeFileProtectionUntilFirstUserAuthentication]
        #endif
        try JSONEncoder().encode(macs).write(to: url, options: options)
        // An atomic write makes a new file each time, without the old one's attributes.
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var file = url
        try file.setResourceValues(values)
    }
}
