import CryptoKit
import Foundation
import OSMatesApplication
import OSMatesDomain
import OSMatesTesting
import Testing

@testable import OSMatesHypervisor

// What a whole machine puts on its buses, by system. The digests of the four desktop systems are those of 0.10.0: a
// guest keeps its drivers by them, and a saved state its devices.
@Suite(.timeLimit(.minutes(1))) struct MachineDevicesTests {
    @Test(arguments: [GuestOperatingSystem.linux, .macOS, .windows, .freeBSD])
    func aDesktopSystemKeepsItsDevices(system: GuestOperatingSystem) throws {
        let devices = try devices(of: system)
        #expect(devices == Self.desktop[system])
    }

    @Test func androidTakesVirtioDevices() throws {
        let without = try devices(of: .android).compactMap { $0.split(separator: "#").first }
        let with = try devices(of: .android, camera: true).compactMap { $0.split(separator: "#").first }
        #expect(!without.contains { $0.contains("VirtioMedia") } && without.contains("15 VirtioBalloon "))
        #expect(
            with == [
                "1 PCIRootPort ", "2 VirtioBlock ", "3 VirtioBlock ", "4 VirtioGPU ", "5 VirtioNet ",
                "6 VirtioNet ", "9 VirtioSocket ", "10 VirtioConsole ", "11 VirtioEntropy ", "12 VirtioTouchscreen ",
                "13 VirtioKeyboard ", "14 VirtioSound ", "15 VirtioMedia ", "16 VirtioBalloon ", "usb 1 USBSerialPort ",
            ])
    }

    // Memory saved by a run with the camera's device does not restore into one without it, nor the other way round.
    @Test(arguments: [true, false]) func aStateNeedsTheCameraItWasSavedWith(saved: Bool) throws {
        let state = try PCIHost(devices: functions(of: .android, camera: saved)).capture()
        try PCIHost(devices: functions(of: .android, camera: saved)).restore(state)
        let other = PCIHost(devices: try functions(of: .android, camera: !saved))
        #expect(throws: (any Error).self) { try other.restore(state) }
    }

    // The digests above cover the offered features; blobs are an Android machine's alone (ADR-0296).
    @Test(arguments: [GuestOperatingSystem.linux, .macOS, .windows, .freeBSD, .android])
    func onlyAndroidsPlainGPUOffersBlobs(system: GuestOperatingSystem) throws {
        let features = try gpuFeatures(of: system)
        #expect(features & ~0x1_3000_0000 == (system == .android ? 0b1010 : 0b0010))
    }

    private static let desktop: [GuestOperatingSystem: [String]] = [
        .linux: [
            "1 PCIRootPort #1084cc7a",
            "2 NVMeController #83d50d37",
            "3 NVMeController #83d50d37",
            "4 VirtioGPU #18353af1",
            "7 VirtioSocket #dbf04454",
            "8 VirtioConsole #2dd8b6ec",
            "9 VirtioEntropy #acf949c1",
            "10 VirtioBalloon #0032c328",
            "usb 1 USBHIDDevice #138a251e",
            "usb 2 USBHIDDevice #32757f09",
            "usb 3 USBSerialPort #f04e436f",
            "usb 9 USBAudioDevice #dabfe413",
            "usb 10 USBHIDDevice #7984fb1e",
        ],
        .macOS: [
            "1 PCIRootPort #1084cc7a",
            "2 NVMeController #83d50d37",
            "3 NVMeController #83d50d37",
            "4 VirtioGPU #f7b5b133",
            "7 VirtioSocket #dbf04454",
            "8 VirtioConsole #2dd8b6ec",
            "9 VirtioEntropy #acf949c1",
            "10 VirtioBalloon #0032c328",
            "usb 1 USBHIDDevice #138a251e",
            "usb 2 USBHIDDevice #32757f09",
            "usb 3 USBSerialPort #f04e436f",
            "usb 9 USBAudioDevice #dabfe413",
            "usb 10 USBHIDDevice #7984fb1e",
        ],
        .windows: [
            "1 XHCIController #75387848",
            "2 NVMeController #83d50d37",
            "3 NVMeController #83d50d37",
            "4 VirtioGPU #dc930733",
            "usb 1 USBHIDDevice #138a251e",
            "usb 2 USBHIDDevice #32757f09",
            "usb 3 USBSerialPort #f04e436f",
            "usb 9 USBAudioDevice #dabfe413",
            "usb 10 USBHIDDevice #7984fb1e",
        ],
        .freeBSD: [
            "1 PCIRootPort #1084cc7a",
            "2 NVMeController #83d50d37",
            "3 NVMeController #83d50d37",
            "4 VirtioGPU #f7b5b133",
            "usb 1 USBHIDDevice #138a251e",
            "usb 2 USBHIDDevice #32757f09",
            "usb 3 USBSerialPort #f04e436f",
            "usb 9 USBAudioDevice #dabfe413",
            "usb 10 USBHIDDevice #7984fb1e",
        ],
    ]

    private typealias Functions = [Int: any PCIFunction & StatefulDevice]

    private func functions(of system: GuestOperatingSystem, camera: Bool = false) throws -> Functions {
        let folder = FileManager.default.temporaryDirectory.appending(path: "devices-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let images = ["one", "two"].map { folder.appending(path: "\($0).img") }
        for image in images { try Data(count: 1 << 20).write(to: image) }
        let boot = FirmwareBoot(
            code: folder.appending(path: "firmware.fd"), variables: folder.appending(path: "nvram.bin"),
            processor: .standard)
        let id = VirtualMachineID(try #require(UUID(uuidString: "6D0C5E3A-3E2B-4C52-9B57-1C1A6D4E2F01")))
        let spec = VirtualMachineSpec(
            id: id, name: "machine", cpuCount: 2, memorySize: 64 << 20, boot: .firmware(boot),
            disks: images.map { DiskSpec(image: $0) }, display: DisplaySpec(width: 1280, height: 800),
            guestSystem: system, camera: CameraSettings(on: camera))
        let machine = try HypervisorMachine(
            spec: spec, boot: boot, powerSource: HypervisorEngine.PowerSource(battery: { nil }, onChange: { _ in }),
            diskImages: FakeDiskImageCopier(), serialPortID: DeviceIdentifiers.serialPort,
            consoleLogs: FakeConsoleLogs(), engineRevision: nil)
        return try machine.makeFunctions(
            graphics: nil, screenRate: nil, setLine: { _, _ in }, sendMessage: { _, _ in })
    }

    private func gpuFeatures(of system: GuestOperatingSystem) throws -> UInt64 {
        try #require(functions(of: system).values.compactMap { $0 as? VirtioGPU }.first).offeredFeatures
    }

    private func devices(of system: GuestOperatingSystem, camera: Bool = false) throws -> [String] {
        let functions = try functions(of: system, camera: camera)
        let slots = functions.sorted { $0.key < $1.key }.map { "\($0.key) \(describe($0.value))" }
        let below = (functions[PCISlots.usb] as? PCIRootPort)?.below ?? functions[PCISlots.usb]
        let controller = try #require(below as? XHCIController)
        let ports = controller.devices.enumerated().compactMap { index, device in
            device.map { "usb \(index + 1) \(describe($0))" }
        }
        return slots + ports
    }

    private func describe(_ function: PCIFunction) -> String {
        var bytes = (0..<4096).map { UInt8(truncatingIfNeeded: function.readConfiguration(at: $0, width: 1)) }
        if let virtio = function as? VirtioPCIFunction {
            bytes += AML.bytes(virtio.offeredFeatures) + virtio.queueSizes.flatMap(AML.bytes)
        }
        return "\(type(of: function)) #\(digest(bytes))"
    }

    private func describe(_ device: any USBDevice) -> String {
        let descriptors = [UInt16(0x0100), 0x0200].flatMap { value -> [UInt8] in
            let setup = USBSetup(requestType: 0x80, request: 6, value: value, index: 0, length: 4096)
            guard case .completed(let data) = device.controlTransfer(setup, data: Data()) else { return [] }
            return Array(data)
        }
        return "\(type(of: device)) #\(digest(descriptors))"
    }

    private func digest(_ bytes: [UInt8]) -> String {
        SHA256.hash(data: bytes).prefix(4).map { String(format: "%02x", $0) }.joined()
    }
}
