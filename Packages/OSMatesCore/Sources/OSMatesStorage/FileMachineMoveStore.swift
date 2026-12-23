import Foundation
import OSMatesApplication
import OSMatesDomain

// The moves to other Macs that haven't ended, beside Remote's other files.
public struct FileMachineMoveStore: MachineMoveStore {
    public let folder: URL

    public init(folder: URL = FileRemoteStore.defaultFolder) {
        self.folder = folder
    }

    public func moves() throws -> [MachineMove] {
        try record.read([MachineMove].self) ?? []
    }

    public func save(_ moves: [MachineMove]) throws {
        try record.write(moves)
    }

    private var record: JSONRecordFile {
        JSONRecordFile(
            file: folder.appending(path: "moves.json"), formatting: [.sortedKeys, .withoutEscapingSlashes],
            isoDates: true, folderPermissions: 0o700)
    }
}
