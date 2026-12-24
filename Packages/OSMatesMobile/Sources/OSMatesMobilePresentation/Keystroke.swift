import Foundation

// A key without a letter, as xterm sends it.
public enum Keystroke: Hashable, Sendable {
    case escape, tab, backTab
    case up, down, right, left, home, end
    case pageUp, pageDown, forwardDelete
    // From 1 to 12.
    case function(Int)

    // `isApplication` is the mode a program such as an editor puts the arrow keys in.
    public func bytes(isControl: Bool = false, isAlt: Bool = false, isApplication: Bool = false) -> Data {
        let modifier = 1 + (isAlt ? 2 : 0) + (isControl ? 4 : 0)
        let isPlain = modifier == 1

        func letter(_ final: String, _ isShort: Bool) -> String {
            isPlain ? "\u{1B}\(isShort ? "O" : "[")\(final)" : "\u{1B}[1;\(modifier)\(final)"
        }
        func number(_ code: Int) -> String { "\u{1B}[\(code)\(isPlain ? "" : ";\(modifier)")~" }

        let text =
            switch self {
            case .escape: isAlt ? "\u{1B}\u{1B}" : "\u{1B}"
            case .tab: isAlt ? "\u{1B}\t" : "\t"
            case .backTab: "\u{1B}[Z"
            case .up: letter("A", isApplication)
            case .down: letter("B", isApplication)
            case .right: letter("C", isApplication)
            case .left: letter("D", isApplication)
            case .home: letter("H", isApplication)
            case .end: letter("F", isApplication)
            case .pageUp: number(5)
            case .pageDown: number(6)
            case .forwardDelete: number(3)
            case .function(let key) where (1...4).contains(key): letter(["P", "Q", "R", "S"][key - 1], true)
            case .function(let key) where (5...12).contains(key):
                number([15, 17, 18, 19, 20, 21, 23, 24][key - 5])
            case .function: ""
            }
        return Data(text.utf8)
    }
}

public struct PastedText: Hashable, Sendable {
    private let text: String

    public init(_ text: String) { self.text = text }

    // Brackets tell the program that nobody typed this. Without its escape the text can't close them early.
    public func bytes(isBracketed: Bool) -> Data {
        let lines = text.replacing("\r\n", with: "\r").replacing("\n", with: "\r")
        guard isBracketed else { return Data(lines.utf8) }
        return Data("\u{1B}[200~\(lines.replacing("\u{1B}", with: ""))\u{1B}[201~".utf8)
    }
}
