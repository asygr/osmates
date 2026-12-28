import Foundation
import OSMatesDomain
import OSMatesTesting
import Testing

@testable import OSMatesHypervisor

extension VirtioDriver {
    // A driver that starts over on its own rings empties them first.
    func clearRings(of queues: Int) {
        setCommon(0x14, 0, width: 1)
        memory.write(Data(count: queues * 0x8000), at: Self.base)
    }
}

// The test plays Linux's virtio_input on one device: the configuration it reads as it probes, a buffer of 8 bytes for
// each event, and the lights it sends (VIRTIO 1.3, 5.8, ADR-0295).
final class InputDriver<Device: VirtioInput> {
    let driver = VirtioDriver()
    private(set) var device: Device
    private let make: (VirtioDriver) -> Device

    init(_ make: @escaping (VirtioDriver) -> Device) {
        self.make = make
        device = make(driver)
        driver.attach(device)
    }

    deinit {
        device.stop()
    }

    func start(buffers: Int = 64, queueSize: UInt16 = 64) {
        driver.clearRings(of: 2)
        driver.start(features: VirtioPCIFunction.version1, queueSizes: [queueSize, queueSize])
        give(buffers)
    }

    func give(_ count: Int, of room: Int = LinuxInputEvent.size) {
        guard count > 0 else { return }
        for _ in 0..<count {
            driver.post(on: VirtioInput.Queue.event, writable: [driver.room(room)])
        }
        driver.notify(VirtioInput.Queue.event)
    }

    // The events since the last call, and as many buffers again.
    func events(givingBack: Bool = true) -> [LinuxInputEvent] {
        let used = driver.used(on: VirtioInput.Queue.event)
        let events = used.compactMap { head, written in
            LinuxInputEvent(
                driver.read(driver.buffers(ofChain: head, on: VirtioInput.Queue.event)[0], count: written))
        }
        if givingBack { give(used.count) }
        return events
    }

    func send(_ event: LinuxInputEvent) {
        driver.post(on: VirtioInput.Queue.status, readable: [driver.buffer(event.bytes)])
        driver.notify(VirtioInput.Queue.status)
    }

    func configuration(_ select: UInt8, _ subselect: UInt8 = 0) -> [UInt8] {
        driver.setCommon(0x2000, UInt64(select), width: 1)
        driver.setCommon(0x2001, UInt64(subselect), width: 1)
        let size = driver.configuration(2, width: 1)
        return (0..<size).map { UInt8(driver.configuration(8 + $0, width: 1)) }
    }

    // A device restored from this one's state, in its place.
    func restore(_ state: DeviceState? = nil) throws -> Device {
        device.quiesce()
        let saved = state ?? device.capture()
        let restored = make(driver)
        do {
            try restored.restore(saved)
        } catch {
            restored.stop()
            throw error
        }
        device.stop()
        device = restored
        driver.takeUp(restored)
        return restored
    }
}

func axis(_ code: UInt16, _ value: Int32) -> LinuxInputEvent { .absolute(code, value) }

@Suite(.timeLimit(.minutes(1))) struct VirtioTouchscreenTests {
    typealias Code = VirtioTouchscreen.Code
    let guest = InputDriver<VirtioTouchscreen> { driver in
        let sender = driver.interruptSender
        return VirtioTouchscreen(
            memory: driver.memory, index: 0, width: 1080, height: 2400, interruptLine: sender.line,
            sendMessage: sender.message)
    }
    var screen: VirtioTouchscreen { guest.device }

    func touch(_ places: [Int: (x: Int, y: Int)]) {
        screen.touch(places, width: 1080, height: 2400)
    }

    @Test func describesItself() {
        #expect(screen.readConfiguration(at: 0, width: 4) == 0x1052_1AF4, "virtio-input, non-transitional")
        #expect(screen.readConfiguration(at: 0x08, width: 4) >> 8 == 0x09_8000, "other input controller")
        #expect(guest.driver.offeredFeatures & 0xFF_FFFF == 0)
        #expect(String(decoding: guest.configuration(1), as: UTF8.self) == "OSMates Touchscreen 1")
        #expect(String(decoding: guest.configuration(2), as: UTF8.self) == "touchscreen/0")
        #expect(guest.configuration(3) == [0x06, 0, 0x09, 0x12, 0x09, 0, 1, 0])
        #expect(guest.configuration(0x10) == [0b10], "INPUT_PROP_DIRECT")
        #expect(guest.configuration(0x11, 1).enumerated().filter { $0.element != 0 }.map(\.offset) == [330 / 8])
        #expect(guest.configuration(0x11, 1).last == 1 << (330 % 8), "BTN_TOUCH alone")
        #expect(guest.configuration(0x11, 3) == [0b11, 0, 0, 0, 0, 1 << 7, 1 << 5 | 1 << 6, 1 << 1])
    }

    // 5.8.5.2: the size is 0 for a selection the device doesn't have.
    @Test func hasNothingForOtherSelections() {
        for (select, subselect): (UInt8, UInt8) in [
            (0, 0), (1, 1), (2, 9), (3, 1), (0x10, 1), (0x11, 0), (0x11, 2), (0x11, 0x11), (0x12, 0x18), (0x7F, 0),
            (0xFF, 0xFF),
        ] {
            #expect(guest.configuration(select, subselect) == [], "\(select), \(subselect)")
            #expect(guest.driver.configuration(8, width: 8) == 0)
        }
        #expect(guest.driver.configuration(0xFF8, width: 8) == 0, "past the structure")
    }

    @Test func rangesFollowTheDisplaysSizeUntilAProbeReadsThem() {
        func maximum(_ code: UInt16) -> [UInt8] { Array(guest.configuration(0x12, UInt8(code))[4..<8]) }
        guest.start()
        screen.resize(width: 1200, height: 1920)
        #expect(guest.configuration(0x12, UInt8(Code.x)).count == 20)
        #expect(maximum(Code.x) == AML.bytes(UInt32(1199)) && maximum(Code.slotX) == AML.bytes(UInt32(1199)))
        screen.resize(width: 600, height: 960)
        #expect(maximum(Code.slotY) == AML.bytes(UInt32(1919)), "one probe reads one size")
        #expect(maximum(Code.slot) == AML.bytes(UInt32(9)))
        #expect(maximum(Code.tracking) == AML.bytes(UInt32(65535)))

        screen.touch([0: (299, 959)], width: 600, height: 960)
        #expect(
            guest.events().filter { [Code.slotX, Code.slotY].contains($0.code) } == [
                axis(Code.slotX, 599), axis(Code.slotY, 1919),
            ])
        guest.driver.setCommon(0x14, 0, width: 1)
        #expect(maximum(Code.slotX) == AML.bytes(UInt32(599)), "the next driver reads the size now")
    }

    @Test func oneFingerGoesDownMovesAndLifts() {
        guest.start()
        touch([0: (100, 200)])
        #expect(
            guest.events() == [
                axis(Code.slot, 0), axis(Code.tracking, 0), axis(Code.slotX, 100), axis(Code.slotY, 200),
                .key(Code.touch, isDown: true), axis(Code.x, 100), axis(Code.y, 200), .report,
            ])
        touch([0: (100, 250)])
        #expect(guest.events() == [axis(Code.slot, 0), axis(Code.slotY, 250), axis(Code.y, 250), .report])
        touch([0: (100, 250)])
        #expect(guest.events() == [], "nothing changed")
        touch([:])
        #expect(
            guest.events() == [
                axis(Code.slot, 0), axis(Code.tracking, -1), .key(Code.touch, isDown: false), .report,
            ])
    }

    @Test func fingersKeepTheirSlots() {
        guest.start()
        touch([0: (1, 1), 1: (2, 2)])
        _ = guest.events()
        touch([1: (3, 2)])
        #expect(
            guest.events() == [
                axis(Code.slot, 0), axis(Code.tracking, -1), axis(Code.slot, 1), axis(Code.slotX, 3), axis(Code.x, 3),
                axis(Code.y, 2), .report,
            ])
        touch([0: (9, 9), 1: (3, 2)])
        #expect(guest.events().contains(axis(Code.tracking, 2)), "another touch has another ID")
    }

    @Test func tenFingersFitOneUpdateAndAnEleventhIsNone() {
        guest.start()
        touch(Dictionary(uniqueKeysWithValues: (0..<11).map { ($0, (x: $0 + 1, y: $0 + 1)) }))
        let events = guest.events()
        #expect(events.count == VirtioTouchscreen.largestUpdate)
        #expect(events.count(where: { $0.code == Code.tracking }) == 10 && events.last == .report)
    }

    // A guest that reads nothing gets whole updates up to the limit, then the newest state: no finger stays down.
    @Test func aSlowGuestNeverMissesAFingerUp() {
        guest.start(buffers: 0)
        for y in 0..<600 {
            touch([0: (5, y)])
        }
        touch([:])
        #expect(screen.backlog < VirtioInput.backlogLimit + VirtioTouchscreen.largestUpdate)
        guest.give(64)
        var events: [LinuxInputEvent] = []
        while true {
            let more = guest.events()
            guard !more.isEmpty else { break }
            events += more
        }
        #expect(events.last == .report)
        #expect(events.last { $0.code == Code.tracking }?.value == -1)
        #expect(events.last { $0.type == LinuxInputEvent.keyType }?.value == 0)
    }

    @Test func updatesStreamThroughATinyQueue() {
        guest.start(buffers: 1, queueSize: 1)
        touch([0: (100, 200)])
        var events: [LinuxInputEvent] = []
        for _ in 0..<8 { events += guest.events() }
        #expect(events.count == 8 && events.last == .report)
    }

    @Test func shortAndReadableBuffersComeBackEmpty() {
        guest.start(buffers: 0)
        guest.give(1, of: 7)
        guest.driver.post(on: VirtioInput.Queue.event, readable: [guest.driver.buffer([1, 2, 3])])
        guest.give(8)
        touch([0: (1, 1)])
        #expect(
            guest.driver.used(on: VirtioInput.Queue.event).map(\.written) == [0, 0] + Array(repeating: 8, count: 8))
    }

    // 2.7.5.2: a loop in the descriptors, which the device takes for a driver that needs a reset.
    @Test func aLoopingChainNeedsAReset() {
        guest.start(buffers: 0)
        let head = guest.driver.post(on: VirtioInput.Queue.event, writable: [guest.driver.room(8)])
        guest.driver.memory.store(UInt16(3), at: VirtioDriver.base + UInt64(head) * 16 + 12)
        guest.driver.memory.store(head, at: VirtioDriver.base + UInt64(head) * 16 + 14)
        guest.driver.notify(VirtioInput.Queue.event)
        #expect(guest.driver.common(0x14, width: 1) & UInt64(VirtioPCIFunction.needsReset) != 0)
        touch([0: (1, 1)])
        guest.start()
        touch([1: (2, 2)])
        #expect(guest.events().contains(axis(Code.tracking, 0)), "it starts over")
    }

    @Test func aResetMidTouchForgetsTheFinger() {
        guest.start()
        touch([0: (1, 1)])
        guest.start()
        #expect(guest.events() == [])
        touch([:])
        #expect(guest.events() == [])
    }

    @Test func aRestoreLiftsWhatTheGuestHolds() throws {
        guest.start(buffers: 10)
        touch([0: (100, 200), 3: (7, 7)])
        #expect(guest.events(givingBack: false).count == 10)
        let saved = guest.device.capture()
        let restored = try guest.restore()
        #expect(restored.capture() == saved)
        restored.resume()
        guest.give(64)
        let events = guest.events()
        #expect(
            events.suffix(6) == [
                axis(Code.slot, 0), axis(Code.tracking, -1), axis(Code.slot, 3), axis(Code.tracking, -1),
                .key(Code.touch, isDown: false), .report,
            ])
        restored.touch([0: (50, 50)], width: 540, height: 1200)
        #expect(guest.events().contains(axis(Code.slotX, 101)), "on the range the guest read")
    }

    @Test func aTouchDuringASaveLiftsAfterIt() {
        guest.start()
        touch([0: (1, 1)])
        _ = guest.events()
        screen.quiesce()
        screen.releaseAll()
        #expect(guest.events() == [])
        screen.resume()
        #expect(guest.events().contains(axis(Code.tracking, -1)))
    }

    @Test func refusesStatesNoGuestLeaves() throws {
        guest.start()
        guest.device.quiesce()
        guard case .input(let good) = guest.device.capture(), case .touchscreen(let touches) = good.contents else {
            Issue.record("not an input device's state")
            return
        }
        var changes: [(String, VirtioInput.SavedState)] = []
        func change(_ name: String, _ body: (inout VirtioInput.SavedState) -> Void) {
            var saved = good
            body(&saved)
            changes.append((name, saved))
        }
        change("part of an event") { $0.waiting = [1, 2, 3] }
        change("too many events") { $0.waiting = [UInt8](repeating: 0, count: 8 * 1024) }
        change("a buffer outside the ring") { $0.eventHeads = [999] }
        change("too many buffers") { $0.eventHeads = [UInt16](repeating: 0, count: 65) }
        change("a keyboard's") { $0.contents = .keyboard(VirtioKeyboard.SavedKeys(told: [], lights: [])) }
        change("another number of fingers") {
            $0.contents = .touchscreen(VirtioTouchscreen.SavedTouches(range: nil, told: [], nextID: 0))
        }
        for size in [VirtioTouchscreen.Size(width: 0, height: 5), VirtioTouchscreen.Size(width: 5, height: .max)] {
            change("a size of \(size)") {
                $0.contents = .touchscreen(
                    VirtioTouchscreen.SavedTouches(range: size, told: touches.told, nextID: 0))
            }
        }
        for (name, saved) in changes {
            #expect(throws: HypervisorError.self, "\(name)") { _ = try guest.restore(.input(saved)) }
        }
        #expect(throws: HypervisorError.self) { _ = try guest.restore(.stateless) }
    }
}

@Suite(.timeLimit(.minutes(1))) struct VirtioKeyboardTests {
    let guest = InputDriver<VirtioKeyboard> { driver in
        let sender = driver.interruptSender
        return VirtioKeyboard(memory: driver.memory, interruptLine: sender.line, sendMessage: sender.message)
    }
    var keyboard: VirtioKeyboard { guest.device }

    @Test func describesItself() {
        #expect(keyboard.readConfiguration(at: 0x08, width: 4) >> 8 == 0x09_0000, "a keyboard controller")
        #expect(String(decoding: guest.configuration(1), as: UTF8.self) == "OSMates Keyboard")
        #expect(guest.configuration(0x10) == [], "no property")
        let keys = guest.configuration(0x11, 1)
        for code: Int in [1, 30, 114, 115, 116, 158, 172, 248, 580] {
            #expect(keys[code / 8] & 1 << (code % 8) != 0, "\(code)")
        }
        #expect(keys[0] & 1 == 0 && keys.count == 73)
        #expect(guest.configuration(0x11, 0x11) == [0b111], "Num Lock, Caps Lock and Scroll Lock")
        #expect(guest.configuration(0x11, 0x14) == [0b11], "the guest repeats keys")
        #expect(guest.configuration(0x12, 0) == [], "no axis")
    }

    @Test func keysGoDownAndUp() {
        guest.start()
        keyboard.set(30, isDown: true)
        keyboard.set(30, isDown: true)
        keyboard.set(30, isDown: false)
        keyboard.set(0x110, isDown: true)
        keyboard.set(0, isDown: true)
        #expect(
            guest.events() == [.key(30, isDown: true), .report, .key(30, isDown: false), .report],
            "a repeat, a button and no key are nothing")
    }

    @Test func releasesEveryKey() {
        guest.start()
        keyboard.set(42, isDown: true)
        keyboard.set(30, isDown: true)
        _ = guest.events()
        keyboard.releaseAll()
        #expect(guest.events() == [.key(30, isDown: false), .key(42, isDown: false), .report])
    }

    @Test func keysBeforeTheDriverAreGone() {
        keyboard.set(30, isDown: true)
        guest.start()
        #expect(guest.events() == [])
    }

    @Test func takesTheGuestsLights() throws {
        guest.start()
        guest.send(LinuxInputEvent(type: LinuxInputEvent.ledType, code: 1, value: 1))
        guest.send(LinuxInputEvent(type: LinuxInputEvent.ledType, code: 9, value: 1))
        guest.send(LinuxInputEvent(type: LinuxInputEvent.keyType, code: 2, value: 1))
        guest.send(.report)
        #expect(keyboard.litLights == [LinuxInputDevices.capsLock])
        // An event cut short, and one with bytes after it.
        guest.driver.post(on: VirtioInput.Queue.status, readable: [guest.driver.buffer([0x11, 0, 0])])
        guest.driver.post(
            on: VirtioInput.Queue.status,
            readable: [
                guest.driver.buffer(
                    LinuxInputEvent(type: LinuxInputEvent.ledType, code: 0, value: 1).bytes + [9, 9, 9])
            ])
        guest.driver.post(on: VirtioInput.Queue.status, writable: [guest.driver.room(8)])
        guest.driver.notify(VirtioInput.Queue.status)
        #expect(keyboard.litLights == [0, 1])
        #expect(guest.driver.used(on: VirtioInput.Queue.status).map(\.written) == [0, 0, 0, 0, 0, 0, 0])
        #expect(try guest.restore().litLights == [0, 1])
        guest.device.resume()
        guest.send(LinuxInputEvent(type: LinuxInputEvent.ledType, code: 1, value: 0))
        #expect(keyboard.litLights == [0])
        guest.start()
        #expect(keyboard.litLights == [])
    }

    @Test func aRestoreLiftsWhatTheGuestHolds() throws {
        guest.start()
        keyboard.set(42, isDown: true)
        _ = guest.events()
        try guest.restore().resume()
        #expect(guest.events() == [.key(42, isDown: false), .report])
    }

    @Test func refusesKeysAndLightsItLacks() {
        guest.device.quiesce()
        guard case .input(var saved) = guest.device.capture() else {
            Issue.record("not an input device's state")
            return
        }
        for keys in [
            VirtioKeyboard.SavedKeys(told: [0x110], lights: []), VirtioKeyboard.SavedKeys(told: [], lights: [3]),
        ] {
            saved.contents = .keyboard(keys)
            #expect(throws: HypervisorError.self) { _ = try guest.restore(.input(saved)) }
        }
    }
}
