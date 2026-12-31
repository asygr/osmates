import Foundation
import OSMatesAndroidDisks
import OSMatesDomain

@testable import OSMatesHypervisor

struct MachineFolder {
    static let memorySize: UInt64 = 4 << 30
    static let cpuCount = 4
    static let dataSize: UInt64 = 16 << 30

    let url: URL
    // A machine a library made (LibraryTrial.swift), whose disks have other names.
    var bundle: MachineBundle? {
        url.pathExtension == MachineBundle.pathExtension ? MachineBundle(url: url) : nil
    }

    var firmware: URL { url.appending(path: "firmware.fd") }
    var variables: URL { url.appending(path: "nvram.bin") }
    var system: URL { bundle?.dataDisk(2) ?? url.appending(path: "system.img") }
    var instance: URL { bundle?.dataDisk(3) ?? url.appending(path: "instance.img") }
    var data: URL { url.appending(path: "disk.img") }
    var saved: URL { url.appending(path: "saved") }

    func prepare(images: URL, hostPackage: URL, options: ProbeOptions) throws {
        let started = ContinuousClock.now
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        let flash = Int(MemoryMap.flashSize)
        let loader = try Data(contentsOf: hostPackage.appending(path: "etc/bootloader_aarch64/bootloader.qemu"))
        guard loader.count <= flash else { throw ProbeError.usage("the bootloader is larger than the flash") }
        try (loader + Data(count: flash - loader.count)).write(to: firmware)
        try Data(count: flash).write(to: variables)
        try AndroidDisks.writeSystem(Self.partitions(in: images), images: images, to: system)
        try AndroidDisks.writeData(size: Self.dataSize, to: data)
        try configure(hostPackage: hostPackage, options: options)
        print("prepared \(url.path) in \(ContinuousClock.now - started)")
        printSizes()
    }

    // An unpacked build's, which nothing checked.
    private static func partitions(in images: URL) -> Set<AndroidImage.Partition> {
        Set(
            AndroidImage.Partition.allCases.filter {
                AndroidImage.Partition.required.contains($0)
                    || FileManager.default.fileExists(atPath: images.appending(path: $0.fileName).path)
            })
    }

    // This machine's own disk anew.
    func configure(hostPackage: URL, options: ProbeOptions) throws {
        if FileManager.default.fileExists(atPath: instance.path) { try FileManager.default.removeItem(at: instance) }
        let signer = try AndroidVerifiedBoot(
            pem: String(contentsOf: hostPackage.appending(path: "etc/cvd_avb_testkey_rsa4096.pem"), encoding: .utf8),
            publicKey: Data(contentsOf: hostPackage.appending(path: "etc/cvd_rsa4096.avbpubkey")))
        let configuration = AndroidBootConfiguration(
            settings: .init(
                serialNumber: "OSMATESANDROID1", memorySize: Self.memorySize, density: options.density,
                hasSerialShell: false, trial: options.properties))
        try AndroidDisks.writeInstance(configuration: configuration, signer: signer, to: instance)
    }

    // As an update does: the image's partitions anew, beside this machine's own and the person's data.
    func replaceSystem(images: URL) throws {
        try FileManager.default.removeItem(at: system)
        try AndroidDisks.writeSystem(Self.partitions(in: images), images: images, to: system)
        printSizes()
    }

    func printSizes() {
        for file in [system, instance, data] {
            let values = try? file.resourceValues(forKeys: [.fileSizeKey, .fileAllocatedSizeKey])
            print(
                "\(file.lastPathComponent): \((values?.fileSize ?? 0) >> 20) MiB, \((values?.fileAllocatedSize ?? 0) >> 20) MiB on disk"
            )
        }
    }
}
