import Foundation
import OSMatesDomain
import Testing

// The size and density of an Android machine (ADR-0296).
@Suite struct AndroidSettingsTests {
    static func machine(_ system: GuestOperatingSystem = .android) -> MachineConfiguration {
        MachineConfiguration(
            name: "phone", operatingSystem: system, cpuCount: 4, memorySize: 4 << 30, diskSize: 64 << 30,
            network: nil, display: .androidPhone, account: GuestAccount(user: "me"), processor: .standard)
    }

    static func spec(of machine: MachineConfiguration) -> VirtualMachineSpec {
        machine.spec(in: MachineBundle(library: URL(filePath: "/Machines"), id: machine.id))
    }

    @Test func aPhoneAndATabletAreSizesItTakes() throws {
        for display in [DisplaySpec.androidPhone, .androidTablet] {
            try display.validate(engine: .hypervisor, system: .android)
        }
        #expect(MachineTemplate.android.display == .androidPhone)
        #expect(DisplayPreset.presets(for: .android).map(\.display) == [.androidPhone, .androidTablet])
        #expect(DisplayPreset.screen(width: 1512, height: 982, backingScale: 2, for: .android) == nil)
    }

    @Test func refusesAScaleAndDensitiesAndroidLacks() {
        #expect(throws: DisplayError.scaleUnavailable(2)) {
            try DisplaySpec(width: 1080, height: 2400, scale: 2).validate(engine: .hypervisor, system: .android)
        }
        for density in [119, 641] {
            #expect(throws: DisplayError.unsupportedAndroidDensity(density)) {
                try DisplaySpec(width: 1080, height: 2400, pixelsPerInch: density)
                    .validate(engine: .hypervisor, system: .android)
            }
        }
    }

    @Test func aNewSizeWaitsForAStart() throws {
        let change = MachineSettingChange.androidDisplay(.androidTablet)
        #expect(change.timing == .anyTime && Self.spec(of: Self.machine()).discDrives == nil)
        try change.validate(for: Self.spec(of: Self.machine()))
        var machine = Self.machine()
        change.apply(to: &machine)
        #expect(machine.display == .androidTablet)
        #expect(throws: DisplayError.self) { try change.validate(for: Self.spec(of: Self.machine(.windows))) }
    }

    @Test func onlyAPhoneOrTabletIsMobile() {
        for system in GuestOperatingSystem.allCases {
            let android = system == .android
            #expect(system.isMobile == android)
            #expect(system.takesDisplayScale == !android && system.resizesWithItsWindow == !android)
        }
    }
}
