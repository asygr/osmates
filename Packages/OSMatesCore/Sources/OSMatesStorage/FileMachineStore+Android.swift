import Foundation
import OSMatesApplication
import OSMatesDomain

// An Android machine's disks and flash (ADR-0296, ADR-0298).
extension FileMachineStore {
    public func stageAndroid(_ configuration: MachineConfiguration, systemDisk: URL) async throws {
        guard let bootloader = androidBootloader, let system = configuration.dataDisks?.first else {
            throw StorageError.readFailed("u-boot.bin", "this copy of OSMates does not carry it")
        }
        let staging = try prepareStaging(for: configuration)
        let written = [
            staging.androidSystemDisk, staging.androidInstanceDisk, staging.rootDisk, staging.firmwareCode,
            staging.variableStore, staging.configuration,
        ]
        do {
            discard(written, of: staging)
            try DiskImageFile.clone(systemDisk, to: staging.androidSystemDisk, size: system.size)
            try DiskImageFile.create(staging.androidInstanceDisk, size: MachineBundle.androidInstanceSize)
            try DiskImageFile.create(staging.rootDisk, size: configuration.diskSize)
            try DiskImageFile.clone(bootloader, to: staging.firmwareCode, size: MachineBundle.androidFlashSize)
            try DiskImageFile.create(staging.variableStore, size: MachineBundle.androidFlashSize)
            try configuration.encoded().write(to: staging.configuration, options: .atomic)
        } catch {
            abandon(staging, written: written)
            if let error = error as? StorageError { throw error }
            throw StorageError.writeFailed(staging.url.path, error.localizedDescription)
        }
    }

    public func replaceAndroidSystem(of id: VirtualMachineID, with systemDisk: URL) async throws {
        let bundle = bundle(for: id)
        guard DiskImageFile.exists(bundle.androidSystemDisk) else { throw StorageError.noBundle(id) }
        try DiskImageFile.replace(bundle.androidSystemDisk, withCopyOf: systemDisk, discard: trash.discard)
        // The cache's is read-only.
        guard chmod(bundle.androidSystemDisk.path, 0o644) == 0 else {
            throw StorageError.writeFailed(bundle.androidSystemDisk.path, String(cString: strerror(errno)))
        }
    }
}
