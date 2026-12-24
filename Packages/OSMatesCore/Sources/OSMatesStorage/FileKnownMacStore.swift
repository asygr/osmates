import Foundation
import OSMatesApplication
import OSMatesDomain

// The Macs this one is a device of and the keys it answers them with, beside Remote's other files: 0600, by osmatesd
// alone.
public struct FileKnownMacStore: KnownMacStore {
    public let folder: URL

    public init(folder: URL = FileRemoteStore.defaultFolder) {
        self.folder = folder
    }

    public func knownMacs() throws -> KnownMacBook {
        try record("known-macs.json").read(KnownMacBook.self) ?? KnownMacBook()
    }

    public func save(_ book: KnownMacBook) throws { try record("known-macs.json").write(book) }

    public func deviceKeys() throws -> MacDeviceKeys? { try record("device-keys.json").read(MacDeviceKeys.self) }

    public func save(_ keys: MacDeviceKeys) throws { try record("device-keys.json").write(keys) }

    private func record(_ name: String) -> JSONRecordFile {
        JSONRecordFile(
            file: folder.appending(path: name), formatting: [.sortedKeys, .withoutEscapingSlashes], isoDates: true,
            folderPermissions: 0o700)
    }
}
