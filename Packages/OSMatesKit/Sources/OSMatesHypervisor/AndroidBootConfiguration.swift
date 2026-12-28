import Foundation
import OSMatesDomain

// What the host tells an Android image for virtual machines: the kernel's command line through the bootloader's
// environment, and the androidboot values init reads.
struct AndroidBootConfiguration {
    // How this machine differs from another of the same image.
    struct Settings {
        var serialNumber: String
        var memorySize: UInt64
        var density: Int
        // A shell on hvc1, for a trial's log.
        var hasSerialShell = false
        // androidboot values besides the usual ones, for a trial.
        var trial: [String: String] = [:]
    }

    enum Failure: Error, Equatable {
        case badValue(String)
        case tooLarge
    }

    // The bootloader's CONFIG_ENV_SIZE.
    static let environmentSize = 4096
    // The PCIe node's name in the device tree (MachineDescription), where init finds the boot disks' partitions.
    static let bootDevices = "3f000000.pcie"

    let settings: Settings

    // The guest's own software in place of hardware the host has none for: Google's development KeyMint and Gatekeeper,
    // SwiftShader; and the camera service that takes virtio-media.
    var values: [(key: String, value: String)] {
        let apex = "androidboot.vendor.apex."
        var values: [(key: String, value: String)] = [
            ("androidboot.boot_devices", Self.bootDevices),
            ("androidboot.serialno", settings.serialNumber),
            ("androidboot.ddr_size", "\(settings.memorySize >> 20)MB"),
            ("androidboot.lcd_density", "\(settings.density)"),
            ("androidboot.setupwizard_mode", "DISABLED"),
            ("androidboot.enable_bootanimation", "1"),
            ("androidboot.enable_confirmationui", "0"),
            ("androidboot.fstab_suffix", "cf.f2fs.hctr2"),
            ("androidboot.hw_timeout_multiplier", "3"),
            ("androidboot.hypervisor.vm.supported", "0"),
            ("androidboot.hypervisor.protected_vm.supported", "0"),
            // The lights service listens on its port, and system_server waits for it.
            ("androidboot.vsock_lights_cid", "\(VirtioSocket.guestCID)"),
            ("androidboot.vsock_lights_port", "6900"),
            ("androidboot.cuttlefish_service_bluetooth_checker", "false"),
            ("androidboot.hardware.gralloc", "minigbm"),
            ("androidboot.hardware.hwcomposer", "ranchu"),
            ("androidboot.hardware.hwcomposer.display_finder_mode", "drm"),
            ("androidboot.hardware.hwcomposer.display_framebuffer_format", "rgba"),
            ("androidboot.hardware.egl", "angle"),
            ("androidboot.hardware.vulkan", "pastel"),
            // Vulkan 1.2 and OpenGL ES 3.1, as their properties encode them.
            ("androidboot.cpuvulkan.version", "\(1 << 22 | 2 << 12)"),
            ("androidboot.opengles.version", "\(3 << 16 | 1)"),
            (apex + "com.google.cf.vulkan", "com.google.cf.vulkan.pastel"),
            (
                apex + "com.android.hardware.graphics.composer",
                "com.android.hardware.graphics.composer.ranchu"
            ),
            (apex + "com.android.hardware.keymint", "com.android.hardware.keymint.rust_nonsecure"),
            (apex + "com.android.hardware.gatekeeper", "com.android.hardware.gatekeeper.nonsecure"),
            (apex + "com.android.hardware.secure_element", "com.android.hardware.secure_element"),
            // Without a modem or a Thread radio on the host, each of these restarts for ever and its clients wait.
            (apex + "com.google.cf.rild", "none"),
            (apex + "com.android.hardware.threadnetwork", "none"),
            (apex + "com.android.hardware.strongbox", "none"),
            (apex + "com.android.hardware.weaver", "none"),
            (apex + "com.google.emulated.camera.provider.hal", "com.google.emulated.camera.provider.hal.v4l2"),
        ]
        if settings.hasSerialShell {
            values += [("androidboot.serialconsole", "1"), ("androidboot.console", "hvc1")]
        } else {
            values.append(("androidboot.serialconsole", "0"))
        }
        // The kernel drops the whole list when a key comes twice.
        for (key, value) in settings.trial.sorted(by: { $0.key < $1.key }) {
            values.removeAll { $0.key == "androidboot.\(key)" }
            values.append(("androidboot.\(key)", value))
        }
        return values
    }

    // Lines of key=value; a value that would end its line or the list's is refused.
    func bootconfig() throws -> Data {
        var text = ""
        for (key, value) in values {
            guard !value.isEmpty,
                value.utf8.allSatisfy({ $0 > 0x20 && $0 < 0x7F && !Array(";#}\"'".utf8).contains($0) })
            else { throw Failure.badValue(key) }
            text += "\(key)=\(value)\n"
        }
        return Data(text.utf8)
    }

    // The environment block the bootloader imports: a CRC-32, then variables each ended by a NUL, and one more. A reboot
    // asked to be quiet stays quiet, which the misc partition says.
    func environment() throws -> Data {
        let quiet =
            "bcb load virtio 0 misc; if bcb test command = boot-quiescent; then "
            + "setenv bootargs \"$bootargs androidboot.quiescent=1\"; bcb clear command; bcb store; fi; "
        let variables = [
            "ethprime=eth1",
            "uenvcmd=setenv bootargs \"$cbootargs console=hvc0 earlycon=pl011,mmio32,0x\(String(MemoryMap.uart, radix: 16))\""
                + " && \(quiet)run bootcmd_android",
        ]
        let body = Data(variables.flatMap { Array($0.utf8) + [0] } + [0])
        guard body.count <= Self.environmentSize - 4 else { throw Failure.tooLarge }
        let padded = [UInt8](body) + [UInt8](repeating: 0xFF, count: Self.environmentSize - 4 - body.count)
        return Data(AML.bytes(CRC32.checksum(padded)) + padded)
    }
}

extension AndroidBootConfiguration.Settings {
    init(spec: VirtualMachineSpec) {
        self.init(
            serialNumber: MachineIdentity(machine: spec.id).serial(of: "android"), memorySize: spec.memorySize,
            density: spec.display?.pixelsPerInch ?? 320)
    }
}
