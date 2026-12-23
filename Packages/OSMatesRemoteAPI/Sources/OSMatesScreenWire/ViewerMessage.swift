import Foundation

// What a viewer sends the Mac.
public enum ViewerMessage: Hashable, Sendable {
    case view(ViewRequest)
    case frameDone(display: UInt8, sequence: UInt32, isShown: Bool, heldMicroseconds: UInt32)
    case keyFrame(display: UInt8)
    // The first input is number 1, the next 2: both ends count, as SSH counts its packets.
    case input(milliseconds: UInt32, ScreenInput)
    case setClipboard(String)
    case getClipboard(serial: UInt32)
    // The time is on the clock of the inputs.
    case markSeen(UInt32, milliseconds: UInt32)

    public func encoded() throws(ScreenWire.Problem) -> Data {
        switch self {
        case .view(let view):
            guard view.displays.count <= ScreenWire.maximumDisplays, Self.isValid(view) else { throw .malformed }
            var out = MessageWriter(0x41, capacity: 5 + 5 * view.displays.count)
            out.put(view.codecs.rawValue)
            out.put(view.frameRate)
            out.put(view.wantsSound)
            out.put(UInt8(view.displays.count))
            for display in view.displays {
                out.put(display.id)
                out.put(display.width)
                out.put(display.height)
            }
            return out.data
        case .frameDone(let display, let sequence, let isShown, let held):
            var out = MessageWriter(0x42)
            out.put(display)
            out.put(sequence)
            out.put(isShown)
            out.put(held)
            return out.data
        case .keyFrame(let display):
            var out = MessageWriter(0x43)
            out.put(display)
            return out.data
        case .input(let milliseconds, let input):
            return try Self.encoded(input, milliseconds)
        case .setClipboard(let text):
            var out = MessageWriter(0x49)
            try out.put(text.utf8, upTo: ScreenWire.maximumClipboard)
            return out.data
        case .getClipboard(let serial):
            var out = MessageWriter(0x4A)
            out.put(serial)
            return out.data
        case .markSeen(let number, let milliseconds):
            var out = MessageWriter(0x4B)
            out.put(number)
            out.put(milliseconds)
            return out.data
        }
    }

    private static func encoded(_ input: ScreenInput, _ milliseconds: UInt32) throws(ScreenWire.Problem) -> Data {
        var out: MessageWriter
        switch input {
        case .key(let usage, let isDown):
            out = MessageWriter(0x44)
            out.put(milliseconds)
            out.put(usage)
            out.put(isDown)
        case .pointer(let display, let buttons, let x, let y):
            out = MessageWriter(0x45)
            out.put(milliseconds)
            out.put(display)
            out.put(buttons.rawValue)
            out.put(x)
            out.put(y)
        case .pointerRelative(let buttons, let dx, let dy):
            out = MessageWriter(0x46)
            out.put(milliseconds)
            out.put(buttons.rawValue)
            out.put(dx)
            out.put(dy)
        case .scroll(let dx, let dy):
            out = MessageWriter(0x47)
            out.put(milliseconds)
            out.put(dx)
            out.put(dy)
        case .text(let text):
            guard ScreenInput.isText(text) else { throw .malformed }
            out = MessageWriter(0x48)
            out.put(milliseconds)
            try out.put(text.utf8, upTo: ScreenWire.maximumText)
        }
        return out.data
    }

    // Nil for a type this version doesn't know, which the reader skips.
    public static func decode(_ data: Data) throws(ScreenWire.Problem) -> ViewerMessage? {
        var from = try MessageReader(data, upTo: ScreenWire.largestToHost)
        switch try from.get(UInt8.self) {
        case 0x41:
            var view = ViewRequest(
                codecs: VideoCodecs(rawValue: try from.get()), frameRate: try from.get(), wantsSound: try from.flag(),
                displays: [])
            let count = try from.get(UInt8.self)
            guard count <= ScreenWire.maximumDisplays else { throw .malformed }
            for _ in 0..<count {
                view.displays.append(
                    ViewRequest.Display(id: try from.get(), width: try from.get(), height: try from.get()))
            }
            guard isValid(view) else { throw .malformed }
            return .view(view)
        case 0x42:
            return .frameDone(
                display: try from.get(), sequence: try from.get(), isShown: try from.flag(),
                heldMicroseconds: try from.get())
        case 0x43:
            return .keyFrame(display: try from.get())
        case 0x44:
            return .input(milliseconds: try from.get(), .key(usage: try from.get(), isDown: try from.flag()))
        case 0x45:
            return .input(
                milliseconds: try from.get(),
                .pointer(
                    display: try from.get(), buttons: PointerButtons(rawValue: try from.get()), x: try from.get(),
                    y: try from.get()))
        case 0x46:
            return .input(
                milliseconds: try from.get(),
                .pointerRelative(
                    buttons: PointerButtons(rawValue: try from.get()), dx: try from.get(), dy: try from.get()))
        case 0x47:
            return .input(milliseconds: try from.get(), .scroll(dx: try from.get(), dy: try from.get()))
        case 0x48:
            let milliseconds = try from.get(UInt32.self)
            let text = try from.restText(upTo: ScreenWire.maximumText)
            guard ScreenInput.isText(text) else { throw .malformed }
            return .input(milliseconds: milliseconds, .text(text))
        case 0x49:
            return .setClipboard(try from.restText(upTo: ScreenWire.maximumClipboard))
        case 0x4A:
            return .getClipboard(serial: try from.get())
        case 0x4B:
            return .markSeen(try from.get(), milliseconds: try from.get())
        default:
            return nil
        }
    }

    private static func isValid(_ view: ViewRequest) -> Bool {
        view.frameRate > 0 && view.displays.allSatisfy { $0.width > 0 && $0.height > 0 }
            && Set(view.displays.map(\.id)).count == view.displays.count
    }
}
