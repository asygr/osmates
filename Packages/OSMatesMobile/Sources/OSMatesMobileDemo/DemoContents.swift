import Foundation
import OSMatesFakeMac
import OSMatesRemoteAPI

extension FakeContents {
    // The names are examples, as on a real Mac, where the person gave them.
    static func demo(name: String) -> FakeContents {
        var contents = FakeContents()
        contents.name = name
        contents.model = "Mac16,9"
        contents.addresses = [.init(host: "demo.local", port: 7331, kind: .init(.localName))]
        contents.machines = [ubuntu, windows, macOS, server, template]
        contents.pictures = ["ubuntu": picture("ubuntu"), "windows": picture("windows")].compactMapValues { $0 }
        contents.screens = [
            "ubuntu": look(
                "ubuntu-screen", typing: CGRect(x: 929, y: 882, width: 17, height: 36), ink: [1, 1, 1],
                paper: [0.19, 0.04, 0.14]),
            "windows": look(
                "windows-screen", typing: CGRect(x: 1952, y: 96, width: 15, height: 40), placeholder: 190,
                ink: [0.1, 0.1, 0.1],
                paper: [1, 1, 1]),
        ].compactMapValues { $0 }
        contents.usage = [
            "ubuntu": .init(diskBytes: 64 << 30, usedBytes: 21 << 30, snapshotBytes: 6 << 30),
            "windows": .init(diskBytes: 128 << 30, usedBytes: 47 << 30, snapshotBytes: 12 << 30),
            "macos": .init(diskBytes: 100 << 30, usedBytes: 38 << 30),
            "server": .init(diskBytes: 32 << 30, usedBytes: 4 << 30),
            "base": .init(diskBytes: 32 << 30, usedBytes: 3 << 30),
        ]
        contents.capabilities = [
            .createMachines, .cloneMachines, .snapshots, .settings, .files, .terminal, .recordings,
        ]
        for machine in contents.machines {
            let summary = machine.summary
            contents.settings[summary.id] = usualSettings(
                name: summary.name, cpuCount: summary.cpuCount ?? 4, memoryBytes: summary.memoryBytes ?? 8 << 30,
                diskBytes: summary.diskBytes ?? 64 << 30)
        }
        contents.addDemoHistory(until: .now)
        contents.addDemoFiles(until: .now)
        contents.addDemoRecordings(until: .now)
        contents.questions = demoQuestions
        contents.catalog = demoCatalog
        return contents
    }

    private static func picture(_ name: String) -> Picture? {
        Bundle.module.url(forResource: name, withExtension: "png").flatMap { try? Data(contentsOf: $0) }
            .map { Picture(png: $0) }
    }

    private static func look(
        _ name: String, typing: CGRect, placeholder: CGFloat = 0, ink: SIMD3<Double>, paper: SIMD3<Double>
    ) -> ScreenLook? {
        Bundle.module.url(forResource: name, withExtension: "heic").flatMap { try? Data(contentsOf: $0) }
            .map { ScreenLook(image: $0, typing: typing, placeholder: placeholder, ink: ink, paper: paper) }
    }

    // The words are the Mac's.
    private static func combinations(_ system: Schemas.System.Value1Payload?) -> [Schemas.KeyCombination] {
        let (control, shift, alt, command) = (0xE0, 0xE1, 0xE2, 0xE3)
        return switch system {
        case .windows:
            [
                .init(title: "Ctrl+Alt+Delete", usages: [control, alt, 0x4C]),
                .init(title: "Ctrl+Shift+Esc (Task Manager)", usages: [control, shift, 0x29]),
                .init(title: "Windows Key", usages: [command]),
                .init(title: "Alt+Tab", usages: [alt, 0x2B]),
                .init(title: "Windows+L (Lock)", usages: [command, 0x0F]),
                .init(title: "Print Screen", usages: [0x46]),
            ]
        case .macOS:
            [
                .init(title: "Command-Tab (App Switcher)", usages: [command, 0x2B]),
                .init(title: "Command-Space (Spotlight)", usages: [command, 0x2C]),
                .init(title: "Lock Screen", usages: [control, command, 0x14]),
            ]
        default:
            [
                .init(title: "Ctrl+Alt+Delete", usages: [control, alt, 0x4C]),
                .init(title: "Windows Key", usages: [command]), .init(title: "Alt+Tab", usages: [alt, 0x2B]),
                .init(title: "Print Screen", usages: [0x46]),
            ]
        }
    }

    private static func machine(
        _ summary: Schemas.MachineSummary, guest: Schemas.Guest, hardware: Schemas.Hardware
    ) -> Schemas.Machine {
        .init(
            summary: summary, displays: [.init(id: 1, width: 2560, height: 1600, isPrimary: true)],
            keyCombinations: combinations(summary.system?.known), guest: guest, hardware: hardware)
    }

    private static var ubuntu: Schemas.Machine {
        machine(
            .init(
                id: "ubuntu", name: "ubuntu-dev", state: .init(.running), system: .init(.linux),
                systemTitle: "Ubuntu 26.04 LTS", cpuCount: 6, memoryBytes: 12 << 30, diskBytes: 64 << 30,
                isTemplate: false, agent: .init(name: "Claude Code", isPaused: false), actions: []),
            guest: .init(agentState: .init(.running), userName: "osmates", isLocked: false, version: "26.04.1 LTS"),
            hardware: .init(
                sharedFolders: [.init(name: "Projects", isReadOnly: false), .init(name: "Fixtures", isReadOnly: true)],
                usbDevices: [], camera: false, microphone: false))
    }

    private static var windows: Schemas.Machine {
        machine(
            .init(
                id: "windows", name: "Windows 11", state: .init(.running), system: .init(.windows),
                systemTitle: "Windows 11 for Arm", cpuCount: 6, memoryBytes: 16 << 30, diskBytes: 128 << 30,
                isTemplate: false, actions: []),
            guest: .init(agentState: .init(.running), userName: "osmates", isLocked: false, version: "26H2"),
            hardware: .init(
                sharedFolders: [], usbDevices: [.init(name: "Security Key", isAttached: true)], camera: false,
                microphone: true, secureBoot: true, tpm: true))
    }

    private static var macOS: Schemas.Machine {
        machine(
            .init(
                id: "macos", name: "Release Tests", state: .init(.suspended), system: .init(.macOS),
                systemTitle: "macOS 27", cpuCount: 4, memoryBytes: 8 << 30, diskBytes: 100 << 30, isTemplate: false,
                actions: []),
            guest: .init(agentState: .init(.running), version: "27.1"),
            hardware: .init(sharedFolders: [], usbDevices: [], camera: false, microphone: false))
    }

    private static var server: Schemas.Machine {
        machine(
            .init(
                id: "server", name: "staging-db", state: .init(.off), system: .init(.linux),
                systemTitle: "Debian 13", cpuCount: 2, memoryBytes: 4 << 30, diskBytes: 32 << 30, isTemplate: false,
                actions: []),
            guest: .init(agentState: .init(.running)),
            hardware: .init(sharedFolders: [], usbDevices: [], camera: false, microphone: false))
    }

    // A template of the person's own.
    private static var template: Schemas.Machine {
        machine(
            .init(
                id: "base", name: "Debian Base", state: .init(.off), system: .init(.linux), systemTitle: "Debian 13",
                cpuCount: 2, memoryBytes: 4 << 30, diskBytes: 32 << 30, isTemplate: true, actions: []),
            guest: .init(agentState: .init(.running)),
            hardware: .init(sharedFolders: [], usbDevices: [], camera: false, microphone: false))
    }
}
