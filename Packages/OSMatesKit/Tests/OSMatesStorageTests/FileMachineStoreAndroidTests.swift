import Foundation
import OSMatesApplication
import OSMatesDomain
import OSMatesStorage
import Testing

// The person's data is the root disk; the image's system and the settings are disks 2 and 3 (ADR-0299).
extension FileMachineStoreTests {
    private func android(_ system: String = "Android 17") async throws -> (FileMachineStore, MachineConfiguration) {
        let bootloader = root.appending(path: "u-boot.bin")
        try Data("u-boot".utf8).write(to: bootloader)
        let store = FileMachineStore(
            library: library, sshConfiguration: root.appending(path: "SSH/config"), androidBootloader: bootloader)
        let image = AndroidImage(
            version: "17", build: "1", buildID: "CP1A", securityPatch: "2026-12-05", pageSize: 4096)
        let disk = try systemDisk(system)
        var machine = MachineConfiguration(
            name: "phone", operatingSystem: .android, cpuCount: 4, memorySize: 4 << 30, diskSize: 1 << 30,
            network: .nat(macAddress: MACAddress.randomLocallyAdministered()),
            display: DisplaySpec(width: 720, height: 1280), account: GuestAccount(user: "me"))
        machine.dataDisks = DataDisk.android(systemSize: UInt64(system.utf8.count), image: image)
        try await store.stageAndroid(machine, systemDisk: disk)
        try await store.commitStaged(machine.id)
        return (store, machine)
    }

    // The cache's, which no one may write.
    private func systemDisk(_ text: String) throws -> URL {
        let disk = root.appending(path: "\(text).img")
        try Data(text.utf8).write(to: disk)
        try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: disk.path)
        return disk
    }

    private func size(_ file: URL) throws -> Int? { try file.resourceValues(forKeys: [.fileSizeKey]).fileSize }

    @Test func stagesAnAndroidMachinesThreeDisksAndItsFlash() async throws {
        let (store, machine) = try await android()
        let bundle = store.bundle(for: machine.id)

        #expect(try Data(contentsOf: bundle.androidSystemDisk) == Data("Android 17".utf8))
        #expect(try size(bundle.androidInstanceDisk) == Int(MachineBundle.androidInstanceSize))
        #expect(try size(bundle.rootDisk) == 1 << 30)
        #expect(try size(bundle.firmwareCode) == Int(MachineBundle.androidFlashSize))
        #expect(try size(bundle.variableStore) == Int(MachineBundle.androidFlashSize))
        #expect(try FileHandle(forReadingFrom: bundle.firmwareCode).read(upToCount: 6) == Data("u-boot".utf8))
        let disks = machine.spec(in: bundle).disks
        #expect(disks.map(\.image) == [bundle.androidSystemDisk, bundle.androidInstanceDisk, bundle.rootDisk])
        #expect(disks.allSatisfy { !$0.readOnly })
    }

    @Test func anUpdateReplacesTheSystemAloneAndARevertBringsItBack() async throws {
        let (store, machine) = try await android()
        let bundle = store.bundle(for: machine.id)
        try Data("a photo".utf8).write(to: bundle.rootDisk)
        let record = SnapshotRecord(name: "before", includesMemory: false, hardware: .test)
        try await store.stageSnapshot(record.id, of: machine.id, withSuspendedMemory: false)
        try await store.commitSnapshot(record, screen: nil, of: machine.id)

        try await store.replaceAndroidSystem(of: machine.id, with: try systemDisk("Android 18"))

        #expect(try Data(contentsOf: bundle.androidSystemDisk) == Data("Android 18".utf8))
        #expect(try Data(contentsOf: bundle.rootDisk) == Data("a photo".utf8))
        #expect(FileManager.default.isWritableFile(atPath: bundle.androidSystemDisk.path))

        try await store.revert(machine.id, to: record.id)
        #expect(try Data(contentsOf: bundle.androidSystemDisk) == Data("Android 17".utf8))
    }

    @Test func refusesAnAndroidMachineWithoutTheBootloader() async throws {
        let machine = configuration()
        await #expect(throws: StorageError.self) {
            try await store.stageAndroid(machine, systemDisk: try systemDisk("Android 17"))
        }
    }
}
