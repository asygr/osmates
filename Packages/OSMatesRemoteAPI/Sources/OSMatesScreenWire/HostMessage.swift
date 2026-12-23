import Foundation

// What the Mac sends a viewer.
public enum HostMessage: Hashable, Sendable {
    case displays([ScreenDisplay])
    case configuration(VideoConfiguration)
    case frame(VideoFrame)
    case pointerImage(PointerImage)
    // The slot is an image's, `ScreenWire.hiddenPointer` or `ScreenWire.pointerInPicture`.
    case pointer(display: UInt8, slot: UInt8, x: UInt16, y: UInt16)
    // One Opus packet, 48 kHz.
    case sound(microseconds: UInt64, packet: Data)
    case inputDone(through: UInt32)
    case clipboardChanged(serial: UInt32, bytes: UInt32)
    case clipboard(serial: UInt32, text: String)
    // 0 while there is a picture, otherwise a `NoPicture` or a later version's reason.
    case status(picture: UInt8, takesInput: Bool)
    case mark(UInt32)

    public func encoded() throws(ScreenWire.Problem) -> Data {
        switch self {
        case .displays(let displays):
            guard displays.count <= ScreenWire.maximumDisplays, Self.areValid(displays) else { throw .malformed }
            var out = MessageWriter(0x01, capacity: 2 + 14 * displays.count)
            out.put(UInt8(displays.count))
            for display in displays {
                out.put(display.id)
                out.put(display.isPrimary)
                out.put(display.width)
                out.put(display.height)
                out.put(display.x)
                out.put(display.y)
            }
            return out.data
        case .configuration(let made):
            guard made.width > 0, made.height > 0, let length = UInt8(exactly: made.codec.utf8.count) else {
                throw .malformed
            }
            var out = MessageWriter(0x02, capacity: 64 + made.record.count)
            out.put(made.display)
            out.put(made.configuration)
            out.put(made.width)
            out.put(made.height)
            out.put(length)
            try out.put(made.codec.utf8, upTo: Int(length))
            try out.put(made.record, upTo: ScreenWire.maximumRecord)
            return out.data
        case .frame(let frame):
            var out = MessageWriter(0x03, capacity: 16 + frame.data.count)
            out.put(frame.display)
            out.put(frame.configuration)
            out.put(frame.isKey)
            out.put(frame.sequence)
            out.put(frame.microseconds)
            try out.put(frame.data, upTo: ScreenWire.largestToViewer - out.data.count)
            return out.data
        case .pointerImage(let image):
            guard ScreenWire.pointerSlots.contains(image.slot) else { throw .malformed }
            var out = MessageWriter(0x04, capacity: 6 + image.png.count)
            out.put(image.slot)
            out.put(image.hotX)
            out.put(image.hotY)
            try out.put(image.png, upTo: ScreenWire.maximumPointerImage)
            return out.data
        case .pointer(let display, let slot, let x, let y):
            var out = MessageWriter(0x05)
            out.put(display)
            out.put(slot)
            out.put(x)
            out.put(y)
            return out.data
        case .sound(let microseconds, let packet):
            var out = MessageWriter(0x06, capacity: 9 + packet.count)
            out.put(microseconds)
            try out.put(packet, upTo: ScreenWire.maximumSound)
            return out.data
        case .inputDone(let through):
            var out = MessageWriter(0x07)
            out.put(through)
            return out.data
        case .clipboardChanged(let serial, let bytes):
            var out = MessageWriter(0x08)
            out.put(serial)
            out.put(bytes)
            return out.data
        case .clipboard(let serial, let text):
            var out = MessageWriter(0x09)
            out.put(serial)
            try out.put(text.utf8, upTo: ScreenWire.maximumClipboard)
            return out.data
        case .status(let picture, let takesInput):
            var out = MessageWriter(0x0A)
            out.put(picture)
            out.put(takesInput)
            return out.data
        case .mark(let number):
            var out = MessageWriter(0x0B)
            out.put(number)
            return out.data
        }
    }

    // Nil for a type this version doesn't know, which the reader skips.
    public static func decode(_ data: Data) throws(ScreenWire.Problem) -> HostMessage? {
        var from = try MessageReader(data, upTo: ScreenWire.largestToViewer)
        switch try from.get(UInt8.self) {
        case 0x01:
            let count = try from.get(UInt8.self)
            guard count <= ScreenWire.maximumDisplays else { throw .malformed }
            var displays: [ScreenDisplay] = []
            for _ in 0..<count {
                displays.append(
                    ScreenDisplay(
                        id: try from.get(), isPrimary: try from.flag(), width: try from.get(), height: try from.get(),
                        x: try from.get(), y: try from.get()))
            }
            guard areValid(displays) else { throw .malformed }
            return .displays(displays)
        case 0x02:
            let (display, configuration) = (try from.get(UInt8.self), try from.get(UInt8.self))
            let (width, height) = (try from.get(UInt16.self), try from.get(UInt16.self))
            guard width > 0, height > 0 else { throw .malformed }
            let length = try from.get(UInt8.self)
            return .configuration(
                VideoConfiguration(
                    display: display, configuration: configuration, width: width, height: height,
                    codec: try from.text(Int(length)), record: try from.rest(upTo: ScreenWire.maximumRecord)))
        case 0x03:
            return .frame(
                VideoFrame(
                    display: try from.get(), configuration: try from.get(), isKey: try from.flag(),
                    sequence: try from.get(), microseconds: try from.get(),
                    data: try from.rest(upTo: ScreenWire.largestToViewer)))
        case 0x04:
            let slot = try from.get(UInt8.self)
            guard ScreenWire.pointerSlots.contains(slot) else { throw .malformed }
            return .pointerImage(
                PointerImage(
                    slot: slot, hotX: try from.get(), hotY: try from.get(),
                    png: try from.rest(upTo: ScreenWire.maximumPointerImage)))
        case 0x05:
            return .pointer(display: try from.get(), slot: try from.get(), x: try from.get(), y: try from.get())
        case 0x06:
            return .sound(microseconds: try from.get(), packet: try from.rest(upTo: ScreenWire.maximumSound))
        case 0x07:
            return .inputDone(through: try from.get())
        case 0x08:
            return .clipboardChanged(serial: try from.get(), bytes: try from.get())
        case 0x09:
            return .clipboard(serial: try from.get(), text: try from.restText(upTo: ScreenWire.maximumClipboard))
        case 0x0A:
            return .status(picture: try from.get(), takesInput: try from.flag())
        case 0x0B:
            return .mark(try from.get())
        default:
            return nil
        }
    }

    private static func areValid(_ displays: [ScreenDisplay]) -> Bool {
        displays.allSatisfy { $0.width > 0 && $0.height > 0 } && Set(displays.map(\.id)).count == displays.count
    }
}
