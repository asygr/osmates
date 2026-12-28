import Foundation
import OSMatesDomain

// A keyboard of every key Linux numbers below the buttons and Android's recent apps, whose lights the guest sets
// (VIRTIO 1.3, 5.8).
final class VirtioKeyboard: VirtioInput, @unchecked Sendable {
    // EV_REP with REP_DELAY and REP_PERIOD: the guest repeats a held key itself.
    private static let repeatType: UInt16 = 0x14
    private static let keyCodes = Array(LinuxInputDevices.keyCodes) + [LinuxKeyCodes.applicationSwitch]
    private static let lightCodes: ClosedRange<UInt16> = 0...2

    private var told: Set<UInt16> = []
    private var now: Set<UInt16> = []
    private var lights: Set<UInt16> = []

    init(
        memory: GuestMemory, powerManaged: Bool = false, interruptLine: @escaping @Sendable (Bool) -> Void,
        sendMessage: @escaping @Sendable (UInt64, UInt32) -> Void
    ) {
        super.init(
            memory: memory, classCode: 0x09_0000,
            description: Description(
                name: "OSMates Keyboard", serial: "keyboard/0", identifier: DeviceIdentifiers.keyboard,
                codes: [
                    LinuxInputEvent.keyType: Self.keyCodes,
                    LinuxInputEvent.ledType: Array(Self.lightCodes), Self.repeatType: [0, 1],
                ]), powerManaged: powerManaged, interruptLine: interruptLine, sendMessage: sendMessage)
    }

    func set(_ code: UInt16, isDown: Bool) {
        deviceLock.withLock {
            guard isDriverReady, Self.keyCodes.contains(code) else { return }
            if isDown { now.insert(code) } else { now.remove(code) }
            follow()
        }
    }

    func releaseAll() {
        deviceLock.withLock {
            now = []
            follow()
        }
    }

    // The lights the guest has on: LED_NUML, LED_CAPSL and LED_SCROLLL.
    var litLights: Set<UInt16> {
        deviceLock.withLock { lights }
    }

    override func takeChanges() -> [LinuxInputEvent] {
        let events =
            told.subtracting(now).sorted().map { LinuxInputEvent.key($0, isDown: false) }
            + now.subtracting(told).sorted().map { LinuxInputEvent.key($0, isDown: true) }
        told = now
        return events
    }

    override func take(status event: LinuxInputEvent) {
        guard event.type == LinuxInputEvent.ledType, Self.lightCodes.contains(event.code) else { return }
        if event.value == 0 { lights.remove(event.code) } else { lights.insert(event.code) }
    }

    override func forgetState() {
        told = []
        now = []
        lights = []
    }

    // MARK: - Saved state (ADR-0064)

    struct SavedKeys: Codable, Equatable, Sendable {
        var told: Set<UInt16>
        var lights: Set<UInt16>
    }

    override func capturedContents() -> Contents {
        .keyboard(SavedKeys(told: told, lights: lights))
    }

    override func restore(contents: Contents) throws {
        guard case .keyboard(let saved) = contents else { throw mismatch() }
        guard saved.told.allSatisfy(Self.keyCodes.contains),
            saved.lights.allSatisfy(Self.lightCodes.contains)
        else { throw invalid("holds a key or a light it does not have") }
        told = saved.told
        now = []
        lights = saved.lights
    }
}
