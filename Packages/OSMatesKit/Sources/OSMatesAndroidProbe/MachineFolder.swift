import Foundation

@testable import OSMatesHypervisor

struct MachineFolder {
    static let memorySize: UInt64 = 4 << 30
    static let cpuCount = 4

    let url: URL

    var firmware: URL { url.appending(path: "firmware.fd") }
    var variables: URL { url.appending(path: "nvram.bin") }
    var system: URL { url.appending(path: "system.img") }
    var instance: URL { url.appending(path: "instance.img") }
    var saved: URL { url.appending(path: "saved") }

    func prepare(images: URL, hostPackage: URL) throws {
        let started = ContinuousClock.now
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        let flash = Int(MemoryMap.flashSize)
        let loader = try Data(contentsOf: hostPackage.appending(path: "etc/bootloader_aarch64/bootloader.qemu"))
        guard loader.count <= flash else { throw ProbeError.usage("the bootloader is larger than the flash") }
        try (loader + Data(count: flash - loader.count)).write(to: firmware)
        try Data(count: flash).write(to: variables)
        let signer = try AndroidVerifiedBoot(
            pem: String(contentsOf: hostPackage.appending(path: "etc/cvd_avb_testkey_rsa4096.pem"), encoding: .utf8),
            publicKey: Data(contentsOf: hostPackage.appending(path: "etc/cvd_rsa4096.avbpubkey")))
        let configuration = AndroidBootConfiguration(
            settings: .init(
                serialNumber: "OSMATESANDROID1", memorySize: Self.memorySize, density: 320, hasSerialShell: false))
        try AndroidDisks(images: images, configuration: configuration, signer: signer).write(
            system: system, instance: instance)
        print("prepared \(url.path) in \(ContinuousClock.now - started)")
        printSizes()
    }

    func printSizes() {
        for file in [system, instance] {
            let values = try? file.resourceValues(forKeys: [.fileSizeKey, .fileAllocatedSizeKey])
            print(
                "\(file.lastPathComponent): \((values?.fileSize ?? 0) >> 20) MiB, \((values?.fileAllocatedSize ?? 0) >> 20) MiB on disk"
            )
        }
    }
}
