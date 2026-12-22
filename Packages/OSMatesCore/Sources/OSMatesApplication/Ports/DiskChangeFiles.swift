import Foundation
import OSMatesDomain

// Where a worker leaves a roaming machine's marks at a clean stop, beside the disks they describe (ADR-0260 point 18).
public protocol DiskChangeFiles: Sendable {
    // As RoamingBundleFiles reads it; nil where the disk has none.
    func stamp(of disk: URL) -> RoamingDiskStamp?
    // Whole and on permanent storage once it returns, or throws.
    func save(_ changes: DiskChanges, to file: URL) throws
}
