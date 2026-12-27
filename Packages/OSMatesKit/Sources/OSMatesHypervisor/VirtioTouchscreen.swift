import Foundation
import OSMatesDomain

// A touchscreen over one display, of Linux's multi-touch protocol B: a slot for each finger, whose tracking ID says
// which touch it is, beside the single touch of the first finger. The guest reads the axes' ranges once, as its driver
// starts, so a finger's place scales from the display's size to the size the display had then (ADR-0295).
final class VirtioTouchscreen: VirtioInput, @unchecked Sendable {
    static let fingers = 10
    // Each finger's slot, ID and two places, then the first finger's key and places, and the report.
    static let largestUpdate = fingers * 4 + 4

    enum Code {
        static let touch: UInt16 = 0x14A
        static let x = LinuxInputDevices.x
        static let y = LinuxInputDevices.y
        static let slot: UInt16 = 0x2F
        static let slotX: UInt16 = 0x35
        static let slotY: UInt16 = 0x36
        static let tracking: UInt16 = 0x39
        // INPUT_PROP_DIRECT.
        static let direct: UInt16 = 0x01
    }

    struct Size: Codable, Equatable, Sendable {
        var width: Int
        var height: Int

        // The largest scanout of the engine's GPU is far below it.
        static let limit = 1 << 16
        var isValid: Bool { (1...Self.limit).contains(width) && (1...Self.limit).contains(height) }
    }

    struct Contact: Codable, Equatable, Sendable {
        var id: UInt16
        var x: Int32
        var y: Int32
    }

    private var size: Size
    private var range: Size?
    private var told = [Contact?](repeating: nil, count: fingers)
    private var now = [Contact?](repeating: nil, count: fingers)
    private var nextID: UInt16 = 0

    init(
        memory: GuestMemory, index: Int, name: String? = nil, width: Int, height: Int, powerManaged: Bool = false,
        interruptLine: @escaping @Sendable (Bool) -> Void, sendMessage: @escaping @Sendable (UInt64, UInt32) -> Void
    ) {
        size = Size(width: max(width, 1), height: max(height, 1))
        let axes = [Code.x, Code.y, Code.slot, Code.slotX, Code.slotY, Code.tracking]
        super.init(
            memory: memory, classCode: 0x09_8000,
            description: Description(
                name: name ?? "OSMates Touchscreen \(index + 1)", serial: "touchscreen/\(index)",
                identifier: DeviceIdentifiers.touchscreen, properties: [Code.direct],
                codes: [LinuxInputEvent.keyType: [Code.touch], LinuxInputEvent.absoluteType: axes]),
            powerManaged: powerManaged, interruptLine: interruptLine, sendMessage: sendMessage)
    }

    // The display's size now, which the next driver to start reads.
    func resize(width: Int, height: Int) {
        guard width > 0, height > 0 else { return }
        deviceLock.withLock { size = Size(width: width, height: height) }
    }

    // Every finger on the glass by its slot, in pixels of a display of `width` by `height`; the others are off it.
    func touch(_ places: [Int: (x: Int, y: Int)], width: Int, height: Int) {
        deviceLock.withLock {
            if width > 0, height > 0 {
                size = Size(width: width, height: height)
            }
            guard isDriverReady else { return }
            let range = latchedRange()
            for slot in now.indices {
                guard let place = places[slot] else {
                    now[slot] = nil
                    continue
                }
                let (x, y) = (
                    Self.position(place.x, of: size.width, on: range.width),
                    Self.position(place.y, of: size.height, on: range.height)
                )
                if now[slot] == nil {
                    now[slot] = Contact(id: nextID, x: x, y: y)
                    nextID &+= 1
                } else {
                    now[slot]?.x = x
                    now[slot]?.y = y
                }
            }
            follow()
        }
    }

    func releaseAll() {
        deviceLock.withLock {
            now = now.map { _ in nil }
            follow()
        }
    }

    // The middle of a pixel, on an axis of `range` pixels.
    static func position(_ pixel: Int, of size: Int, on range: Int) -> Int32 {
        let pixel = min(max(pixel, 0), size - 1)
        return Int32(min((2 * pixel + 1) * range / (2 * size), range - 1))
    }

    private func latchedRange() -> Size {
        let latched = range ?? size
        range = latched
        return latched
    }

    override func axis(_ code: UInt16) -> Axis? {
        switch code {
        case Code.x, Code.slotX: Axis(maximum: Int32(latchedRange().width - 1))
        case Code.y, Code.slotY: Axis(maximum: Int32(latchedRange().height - 1))
        case Code.slot: Axis(maximum: Int32(Self.fingers - 1))
        case Code.tracking: Axis(maximum: Int32(UInt16.max))
        default: nil
        }
    }

    override func takeChanges() -> [LinuxInputEvent] {
        var events: [LinuxInputEvent] = []
        for slot in now.indices where now[slot] != told[slot] {
            events.append(.absolute(Code.slot, Int32(slot)))
            guard let finger = now[slot] else {
                events.append(.absolute(Code.tracking, -1))
                continue
            }
            let last = told[slot].flatMap { $0.id == finger.id ? $0 : nil }
            if last == nil { events.append(.absolute(Code.tracking, Int32(finger.id))) }
            if last?.x != finger.x { events.append(.absolute(Code.slotX, finger.x)) }
            if last?.y != finger.y { events.append(.absolute(Code.slotY, finger.y)) }
        }
        let (first, last) = (now.lazy.compactMap(\.self).first, told.lazy.compactMap(\.self).first)
        if (first == nil) != (last == nil) {
            events.append(.key(Code.touch, isDown: first != nil))
        }
        if let first {
            if last?.x != first.x { events.append(.absolute(Code.x, first.x)) }
            if last?.y != first.y { events.append(.absolute(Code.y, first.y)) }
        }
        told = now
        return events
    }

    override func forgetState() {
        range = nil
        told = told.map { _ in nil }
        now = told
        nextID = 0
    }

    // MARK: - Saved state (ADR-0064)

    struct SavedTouches: Codable, Equatable, Sendable {
        var range: Size?
        var told: [Contact?]
        var nextID: UInt16
    }

    override func capturedContents() -> Contents {
        .touchscreen(SavedTouches(range: range, told: told, nextID: nextID))
    }

    override func restore(contents: Contents) throws {
        guard case .touchscreen(let saved) = contents else { throw mismatch() }
        guard saved.told.count == Self.fingers, saved.range?.isValid ?? true else {
            throw invalid("has fingers or a size no display has")
        }
        range = saved.range
        told = saved.told
        now = told.map { _ in nil }
        nextID = saved.nextID
    }
}
