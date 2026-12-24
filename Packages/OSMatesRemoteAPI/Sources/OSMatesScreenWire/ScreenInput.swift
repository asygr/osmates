public struct PointerButtons: OptionSet, Hashable, Sendable {
    public let rawValue: UInt8
    // Bits without a button are ignored.
    public init(rawValue: UInt8) { self.rawValue = rawValue & 0b11111 }
    // The HID Button page's order, bit 0 first, as a USB mouse reports it.
    public static let left = PointerButtons(rawValue: 1)
    public static let right = PointerButtons(rawValue: 2)
    public static let middle = PointerButtons(rawValue: 4)
    public static let back = PointerButtons(rawValue: 8)
    public static let forward = PointerButtons(rawValue: 16)
}

public enum ScreenInput: Hashable, Sendable {
    // A usage on the HID Keyboard/Keypad page.
    case key(usage: UInt16, isDown: Bool)
    // The place is `ScreenWire.place(ofPixel:side:)`.
    case pointer(display: UInt8, buttons: PointerButtons, x: UInt16, y: UInt16)
    case pointerRelative(buttons: PointerButtons, dx: Int16, dy: Int16)
    // In 1/120 of a notch, positive down and right.
    case scroll(dx: Int16, dy: Int16)
    // One `typing(_:)` made.
    case text(String)

    public var buttons: PointerButtons? {
        switch self {
        case .pointer(_, let buttons, _, _), .pointerRelative(let buttons, _, _): buttons
        case .key, .scroll, .text: nil
        }
    }

    // One move for two in a row, for moves that both change no button. Nil when they can't be one.
    public func merged(after last: ScreenInput) -> ScreenInput? {
        switch (last, self) {
        case (.pointer, .pointer): return self
        case (.pointerRelative(_, let x, let y), .pointerRelative(let buttons, let dx, let dy)):
            let (sumX, overX) = x.addingReportingOverflow(dx)
            let (sumY, overY) = y.addingReportingOverflow(dy)
            return overX || overY ? nil : .pointerRelative(buttons: buttons, dx: sumX, dy: sumY)
        default: return nil
        }
    }
}

extension ScreenInput {
    private static let controlKeys: [Character: UInt16] = ["\n": 0x28, "\r\n": 0x28, "\r": 0x28, "\t": 0x2B]

    // What an input method finished, as inputs the host takes: line ends and tabs are keys, the rest is cut between
    // characters. A paste goes through the clipboard.
    public static func typing(_ text: String) -> [ScreenInput] {
        var made: [ScreenInput] = []
        var part = ""
        func flush() {
            if !part.isEmpty { made.append(.text(part)) }
            part = ""
        }
        for character in text {
            if let usage = controlKeys[character] {
                flush()
                made += [.key(usage: usage, isDown: true), .key(usage: usage, isDown: false)]
                continue
            }
            guard isText(String(character)) else { continue }
            if part.utf8.count + character.utf8.count > ScreenWire.maximumText { flush() }
            part.append(character)
        }
        flush()
        return made
    }

    // Return, Tab and Delete are keys, and no two guests agree on what another control character in text means.
    static func isText(_ text: String) -> Bool {
        (1...ScreenWire.maximumText).contains(text.utf8.count)
            && !text.unicodeScalars.contains { $0.properties.generalCategory == .control }
    }
}
