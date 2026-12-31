import Foundation
import OSMatesPlatform

// Where Quick Look's copies of screens are, which the app empties at launch.
enum QuickLookFolders {
    static let recordings = folder("Recording Screens")
    static let snapshots = folder("Snapshot Screens")

    // Resolved: HostFiles writes only along a path without a link, and /var is one. The temporary folder is the
    // person's, which other apps share.
    private static func folder(_ name: String) -> URL {
        let temporary = URL.temporaryDirectory.path(percentEncoded: false)
        let resolved = (try? HostFiles().resolve(temporary).path) ?? temporary
        return URL(filePath: resolved, directoryHint: .isDirectory)
            .appending(path: Bundle.main.bundleIdentifier ?? "com.osmates.OSMates", directoryHint: .isDirectory)
            .appending(path: name, directoryHint: .isDirectory)
    }
}
