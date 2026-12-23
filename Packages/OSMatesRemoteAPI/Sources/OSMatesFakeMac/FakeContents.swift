import Foundation
import OSMatesRemoteAPI
import OSMatesRemoteProtocol

// What a FakeMac has. The default is little, for tests of the contract.
public struct FakeContents: Sendable {
    public typealias Schemas = Components.Schemas

    public struct Picture: Sendable {
        public var png: Data
        // Another one is another ETag.
        public var version: Int

        public init(png: Data, version: Int = 1) {
            self.png = png
            self.version = version
        }
    }

    public var name = "Mac Studio"
    public var model: String?
    public var macOSVersion = "27.1"
    public var appVersion = "0.9.0"
    public var addresses = [Schemas.Address(host: "mac-studio.local", port: 7331, kind: .init(.localName))]
    public var machines = [machine("m1", "Debian"), machine("m2", "Windows 11"), machine("m3", "Ubuntu CI")]
    // By machine.
    public var pictures = ["m1": Picture(png: Data([0x89, 0x50, 0x4E, 0x47]))]
    public var usage: [String: Schemas.Usage] = [:]
    // What a machine's screen shows. One without a look sends no frames.
    public var screens: [String: ScreenLook] = [:]

    public init() {}

    private static func machine(_ id: String, _ name: String) -> Schemas.Machine {
        let running = ProblemError(409, .machineRunning, "“\(name)” is running. Shut it down first.").problem
        return .init(
            summary: .init(
                id: id, name: name, state: .init(.running), isTemplate: false,
                actions: [
                    .init(kind: .init(.start), isAvailable: false, risk: .init(.ordinary)),
                    .init(kind: .init(.delete), isAvailable: false, risk: .init(.confirm), problem: running),
                ]),
            displays: [.init(id: 1, width: 1920, height: 1200, isPrimary: true)],
            keyCombinations: [.init(title: "Ctrl+Alt+Delete", usages: [0xE0, 0xE2, 0x4C])],
            guest: .init(agentState: .init(.running)), hardware: .init(sharedFolders: [], usbDevices: []))
    }
}
