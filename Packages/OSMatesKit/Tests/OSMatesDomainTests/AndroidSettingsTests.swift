import Foundation
import OSMatesDomain
import Testing

// The size, density and place of an Android machine (ADR-0296).
@Suite struct AndroidSettingsTests {
    static let hanoi = MachineLocation.place(latitude: 21.0285, longitude: 105.8542)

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

    @Test func aPlaceAppliesAtOnceAndOnlyToAndroid() throws {
        let change = MachineSettingChange.location(Self.hanoi)
        #expect(change.timing == .live)
        var machine = Self.machine()
        try change.validate(for: Self.spec(of: machine))
        change.apply(to: &machine)
        #expect(machine.guestLocation == Self.hanoi && Self.spec(of: machine).location == Self.hanoi)
        MachineSettingChange.location(nil).apply(to: &machine)
        #expect(machine.guestLocation == nil)
        #expect(throws: LocationError.notOnThisMachine) {
            try change.validate(for: Self.spec(of: Self.machine(.windows)))
        }
    }

    @Test(arguments: [(91.0, 0.0), (0, 181), (.nan, 0), (0, .infinity)])
    func refusesAPlaceOffTheGlobe(latitude: Double, longitude: Double) {
        let change = MachineSettingChange.location(.place(latitude: latitude, longitude: longitude))
        #expect(throws: LocationError.invalidPlace) { try change.validate(for: Self.spec(of: Self.machine())) }
    }

    // Neither the change's line nor the audit says where.
    @Test func saysNothingOfThePlace() throws {
        #expect(!MachineSettingChange.location(Self.hanoi).description.contains("21"))
        let encoded = try JSONEncoder().encode(Self.hanoi)
        #expect(try JSONDecoder().decode(MachineLocation.self, from: encoded) == Self.hanoi)
    }

    @Test func onlyAPhoneOrTabletIsMobile() {
        for system in GuestOperatingSystem.allCases {
            let android = system == .android
            #expect(system.isMobile == android && system.takesLocation == android)
            #expect(system.takesDisplayScale == !android && system.resizesWithItsWindow == !android)
        }
    }
}
