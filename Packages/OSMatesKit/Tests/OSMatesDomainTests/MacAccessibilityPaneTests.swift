import OSMatesDomain
import Testing

struct MacAccessibilityPaneTests {
    @Test func followsTheVersionTheAgentNames() {
        #expect(MacAccessibilityPane(operatingSystem: "macOS 27.3") == .systemAndAppProtectionOverride)
        #expect(MacAccessibilityPane(operatingSystem: "macOS 27.10") == .systemAndAppProtectionOverride)
        #expect(MacAccessibilityPane(operatingSystem: "macOS 28") == .systemAndAppProtectionOverride)
        #expect(MacAccessibilityPane(operatingSystem: "macOS 27.2.1") == .deviceControlAndDataAccess)
        #expect(MacAccessibilityPane(operatingSystem: "macOS 27.0.1") == .deviceControlAndDataAccess)
        #expect(MacAccessibilityPane(operatingSystem: "macOS 26.4") == .accessibility)
        #expect(MacAccessibilityPane(operatingSystem: "macOS 15.7.1") == .accessibility)
    }

    @Test func noVersionNamesNoPane() {
        for system in [
            "macOS", "macOS ", "macOS beta", "Debian GNU/Linux 13 (trixie)", "Windows 11", "27.2", "macOS +27.2",
            "macOS -0",
        ] {
            #expect(MacAccessibilityPane(operatingSystem: system) == nil, "\(system)")
        }
    }

    @Test func namesThePathInSystemSettings() {
        #expect(
            MacAccessibilityPane.path(of: .systemAndAppProtectionOverride)
                == "System Settings > Privacy & Security > System & App Protection Override")
        #expect(
            MacAccessibilityPane.path(of: .deviceControlAndDataAccess)
                == "System Settings > Privacy & Security > Device Control and Data Access")
        #expect(MacAccessibilityPane.path(of: .accessibility) == "System Settings > Privacy & Security > Accessibility")
        #expect(
            MacAccessibilityPane.path(of: nil)
                == "System Settings > Privacy & Security > System & App Protection Override (Device Control and Data "
                + "Access in macOS 27 to 27.2, Accessibility before)")
    }
}
