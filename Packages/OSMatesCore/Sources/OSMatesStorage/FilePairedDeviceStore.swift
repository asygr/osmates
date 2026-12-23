import CryptoKit
import Foundation
import OSMatesApplication
import OSMatesDomain

// The remote API's devices in one file, and one more for each Idempotency-Key, beside Remote's others: 0600, written
// whole, by osmatesd alone.
public struct FilePairedDeviceStore: PairedDeviceStore {
    public let folder: URL

    public init(folder: URL = FileRemoteStore.defaultFolder) {
        self.folder = folder
    }

    var devicesFile: URL { folder.appending(path: "paired-devices.json") }
    var requestsFolder: URL { folder.appending(path: "Requests", directoryHint: .isDirectory) }

    public func load() throws -> PairedDeviceBook {
        try record(devicesFile).read(PairedDeviceBook.self) ?? PairedDeviceBook()
    }

    public func save(_ book: PairedDeviceBook) throws {
        try record(devicesFile).write(book)
    }

    public func attempt(of device: RemoteDeviceID, key: String) throws -> DeviceAttempt? {
        try record(file(of: device, key: key)).read(DeviceAttempt.self)
    }

    public func save(_ attempt: DeviceAttempt) throws {
        let file = file(of: attempt.device, key: attempt.key)
        try record(file).write(attempt)
        let kept = try files(in: folder(of: attempt.device))
        guard kept.count > DeviceAttempt.perDevice else { return }
        for old in kept.sorted(by: { $0.written < $1.written }).dropLast(DeviceAttempt.perDevice)
        where old.file.lastPathComponent != file.lastPathComponent {
            try? FileManager.default.removeItem(at: old.file)
        }
    }

    public func removeAttempt(of device: RemoteDeviceID, key: String) throws {
        try remove(file(of: device, key: key))
    }

    public func removeAttempts(of device: RemoteDeviceID) throws {
        try remove(folder(of: device))
    }

    // Written last when it was answered, which is never before it began.
    public func removeOldAttempts(at now: Date) throws {
        let devices = try contents(of: requestsFolder, keys: [])
        for device in devices {
            for entry in try files(in: device) where now >= entry.written + DeviceAttempt.lifetime {
                try? FileManager.default.removeItem(at: entry.file)
            }
        }
    }

    private func folder(of device: RemoteDeviceID) -> URL {
        requestsFolder.appending(path: device.rawValue, directoryHint: .isDirectory)
    }

    // The key is the client's text, so its digest names the file.
    private func file(of device: RemoteDeviceID, key: String) -> URL {
        folder(of: device).appending(path: SHA256.hash(data: Data(key.utf8)).hexText + ".json")
    }

    private func files(in folder: URL) throws -> [(file: URL, written: Date)] {
        try contents(of: folder, keys: [.contentModificationDateKey]).map { file in
            let values = try? file.resourceValues(forKeys: [.contentModificationDateKey])
            return (file, values?.contentModificationDate ?? .distantPast)
        }
    }

    private func contents(of folder: URL, keys: [URLResourceKey]) throws -> [URL] {
        do {
            return try FileManager.default.contentsOfDirectory(
                at: folder, includingPropertiesForKeys: keys, options: .skipsHiddenFiles)
        } catch CocoaError.fileReadNoSuchFile {
            return []
        } catch {
            throw StorageError.readFailed(folder.path, error.localizedDescription)
        }
    }

    private func remove(_ file: URL) throws {
        do {
            try FileManager.default.removeItem(at: file)
        } catch CocoaError.fileNoSuchFile {
            return
        } catch {
            throw StorageError.writeFailed(file.path, error.localizedDescription)
        }
    }

    private func record(_ file: URL) -> JSONRecordFile {
        JSONRecordFile(
            file: file, formatting: [.sortedKeys, .withoutEscapingSlashes], isoDates: true, folderPermissions: 0o700)
    }
}
