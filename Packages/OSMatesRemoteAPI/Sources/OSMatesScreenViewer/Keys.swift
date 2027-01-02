import Foundation
import OSMatesScreenWire

// Usages of the HID Usage Tables' Keyboard/Keypad page.
public enum KeyUsage {
    public static let `return`: UInt16 = 0x28
    public static let escape: UInt16 = 0x29
    public static let delete: UInt16 = 0x2A
    public static let tab: UInt16 = 0x2B
    public static let space: UInt16 = 0x2C
    public static let right: UInt16 = 0x4F
    public static let left: UInt16 = 0x50
    public static let down: UInt16 = 0x51
    public static let up: UInt16 = 0x52
    public static let pageUp: UInt16 = 0x4B
    public static let pageDown: UInt16 = 0x4E
    public static let home: UInt16 = 0x4A
    public static let end: UInt16 = 0x4D
    public static let forwardDelete: UInt16 = 0x4C
    public static let control: UInt16 = 0xE0
    public static let shift: UInt16 = 0xE1
    public static let option: UInt16 = 0xE2
    public static let command: UInt16 = 0xE3
    // Android's buttons, on usages its page reserves.
    public static let androidBack: UInt16 = 0xA5
    public static let androidHome: UInt16 = 0xA6
    public static let androidRecents: UInt16 = 0xA7

    // F1 to F12.
    public static func function(_ number: Int) -> UInt16 { 0x39 + UInt16(number) }

    private static let plain: [Character: UInt16] = {
        var usages: [Character: UInt16] = [
            "\n": `return`, "\t": tab, " ": space, "-": 0x2D, "=": 0x2E, "[": 0x2F, "]": 0x30, "\\": 0x31, ";": 0x33,
            "'": 0x34, "`": 0x35, ",": 0x36, ".": 0x37, "/": 0x38,
        ]
        for (index, letter) in "abcdefghijklmnopqrstuvwxyz1234567890".enumerated() {
            usages[letter] = 0x04 + UInt16(index)
        }
        return usages
    }()

    private static let shifted: [Character: Character] = Dictionary(
        uniqueKeysWithValues: zip("!@#$%^&*()_+{}|:\"~<>?", "1234567890-=[]\\;'`,./"))

    // On a US keyboard. Nil for a character without a key.
    public static func keys(for character: Character) -> [UInt16]? {
        if let usage = plain[character] { return [usage] }
        let lower = shifted[character] ?? character.lowercased().first ?? character
        return plain[lower].map { [shift, $0] }
    }
}

// An input method replaces letters it already gave, and the machine then needs Delete keys before the text.
public struct TypedText: Sendable {
    static let longest = 200

    public private(set) var text = ""

    public init() {}

    public mutating func change(to new: String) -> [ScreenInput] {
        let new = new.precomposedStringWithCanonicalMapping
        let kept = zip(text, new).prefix { $0 == $1 }.count
        let taken = text.count - kept
        text = new
        return (0..<taken).flatMap { _ in ScreenInput.tapping(KeyUsage.delete) }
            + ScreenInput.typing(String(new.dropFirst(kept)))
    }

    // An input method looks back at most to the start of the line.
    public var isDone: Bool { text.last?.isNewline == true || (text.count > Self.longest && text.last == " ") }

    public mutating func reset() { text = "" }
}

extension ScreenInput {
    static func tapping(_ usage: UInt16) -> [ScreenInput] {
        [.key(usage: usage, isDown: true), .key(usage: usage, isDown: false)]
    }
}
