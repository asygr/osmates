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
        contents.machines = [ubuntu, windows, macOS, server]
        contents.pictures = ["ubuntu": picture("ubuntu"), "windows": picture("windows")].compactMapValues { $0 }
        contents.usage = [
            "ubuntu": .init(diskBytes: 64 << 30, usedBytes: 21 << 30, snapshotBytes: 6 << 30),
            "windows": .init(diskBytes: 128 << 30, usedBytes: 47 << 30, snapshotBytes: 12 << 30),
            "macos": .init(diskBytes: 100 << 30, usedBytes: 38 << 30),
            "server": .init(diskBytes: 32 << 30, usedBytes: 4 << 30),
        ]
        return contents
    }

    private static func picture(_ name: String) -> Picture? {
        Bundle.module.url(forResource: name, withExtension: "png").flatMap { try? Data(contentsOf: $0) }
            .map { Picture(png: $0) }
    }

    private static func machine(
        _ summary: Schemas.MachineSummary, guest: Schemas.Guest, hardware: Schemas.Hardware, snapshotCount: Int
    ) -> Schemas.Machine {
        .init(
            summary: summary, displays: [.init(id: 1, width: 2560, height: 1600, isPrimary: true)],
            keyCombinations: [], guest: guest, hardware: hardware, snapshotCount: snapshotCount)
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
                usbDevices: [], camera: false, microphone: false),
            snapshotCount: 4)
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
                microphone: true, secureBoot: true, tpm: true),
            snapshotCount: 2)
    }

    private static var macOS: Schemas.Machine {
        machine(
            .init(
                id: "macos", name: "Release Tests", state: .init(.suspended), system: .init(.macOS),
                systemTitle: "macOS 27", cpuCount: 4, memoryBytes: 8 << 30, diskBytes: 100 << 30, isTemplate: false,
                actions: []),
            guest: .init(agentState: .init(.running), version: "27.1"),
            hardware: .init(sharedFolders: [], usbDevices: [], camera: false, microphone: false), snapshotCount: 1)
    }

    private static var server: Schemas.Machine {
        machine(
            .init(
                id: "server", name: "staging-db", state: .init(.off), system: .init(.linux),
                systemTitle: "Debian 13", cpuCount: 2, memoryBytes: 4 << 30, diskBytes: 32 << 30, isTemplate: false,
                actions: []),
            guest: .init(agentState: .init(.running)),
            hardware: .init(sharedFolders: [], usbDevices: [], camera: false, microphone: false), snapshotCount: 0)
    }
}
