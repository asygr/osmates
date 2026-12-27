import OSMatesDomain
import Testing

@testable import OSMatesHypervisor

// No machine made before ADR-0295 sees another device, or one in another place.
@Suite struct VirtioTouchDevicesTests {
    @Test func noDesktopSystemTakesThem() {
        for system in [GuestOperatingSystem.linux, .macOS, .windows, .freeBSD] {
            #expect(!system.takesVirtioInputAndSound, "\(system)")
        }
    }

    @Test func theOtherDevicesKeepTheirSlots() throws {
        let desktop = try #require(PCISlots(diskCount: 2))
        #expect((desktop.disk(0), desktop.display, desktop.network, desktop.fileSystem) == (2, 4, 5, 6))
        #expect(desktop.inputCount == 0)
        #expect(
            [desktop.socket, desktop.console, desktop.entropy, desktop.sound, desktop.balloon] == [
                nil, nil, nil, nil, nil,
            ])
        let linux = try #require(
            PCISlots(diskCount: 2, socket: true, console: true, entropy: true, balloon: true))
        #expect([linux.socket, linux.console, linux.entropy, linux.sound, linux.balloon] == [7, 8, 9, nil, 10])
        #expect(PCISlots(diskCount: 24, socket: true, console: true, entropy: true, balloon: true)?.balloon == nil)
        #expect(PCISlots(diskCount: 27) != nil && PCISlots(diskCount: 28) == nil)
    }

    @Test func theyTakeTheNumbersAfterTheEntropyDevice() throws {
        let slots = try #require(
            PCISlots(diskCount: 2, socket: true, console: true, entropy: true, balloon: true, inputs: 3, sound: true))
        #expect(slots.entropy == 9 && (0..<3).map(slots.input) == [10, 11, 12])
        #expect(slots.sound == 13 && slots.balloon == 14)
        func fits(_ disks: Int) -> PCISlots? {
            PCISlots(
                diskCount: disks, socket: true, console: true, entropy: true, balloon: true, inputs: 2, sound: true)
        }
        #expect(fits(21)?.sound == 31 && fits(21)?.balloon == nil)
        #expect(fits(22) == nil)
    }
}
