import Darwin
import Foundation
import OSMatesApplication
import OSMatesDomain

// The engine's marks in a bundle's `roaming/changes.json` (ADR-0260 point 18): the worker writes them whole at a clean
// stop, and osmatesd reads them, bounded and not through a link, and takes them away before the next run.
public struct FileDiskChangeFiles: DiskChangeFiles {
    public init() {}

    public func stamp(of disk: URL) -> RoamingDiskStamp? {
        try? FileRoamingBundleFiles.stamp(of: disk)
    }

    public func save(_ changes: DiskChanges, to file: URL) throws {
        try FileRoamingBundleFiles.makeFolder(of: file)
        try DurableFile.replace(file, with: try JSONEncoder().encode(changes))
    }

    // Nil where there are none, or they are no plain file, larger than an index can be, or don't decode.
    static func read(_ file: URL) -> DiskChanges? {
        let descriptor = Darwin.open(file.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else { return nil }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        var status = stat()
        guard fstat(descriptor, &status) == 0, status.st_mode & S_IFMT == S_IFREG,
            status.st_size <= FileRoamingBundleFiles.largestIndex,
            let data = try? handle.read(upToCount: FileRoamingBundleFiles.largestIndex + 1),
            data.count <= FileRoamingBundleFiles.largestIndex
        else { return nil }
        return try? JSONDecoder().decode(DiskChanges.self, from: data)
    }
}
