import Foundation
import OSMatesScreenWire
import Testing

@testable import OSMatesScreenViewer

@Suite(.timeLimit(.minutes(1))) struct InputTests {
    func inputs(_ messages: [Data]) throws -> [ScreenInput] {
        try messages.map { data in
            guard case .input(_, let input)? = try ViewerMessage.decode(data) else {
                throw ScreenWire.Problem.malformed
            }
            return input
        }
    }

    func move(_ x: UInt16, _ buttons: PointerButtons = []) -> ScreenInput {
        .pointer(display: 0, buttons: buttons, x: x, y: 0)
    }

    @Test func movesThatWaitBecomeOneAndAPressStays() throws {
        var window = InputWindow()
        var sent = 0
        for index in 0..<64 { sent += window.add(move(UInt16(index)), time: UInt32(index)).count }
        #expect(sent == 64)
        for (index, input) in [move(100), move(101), move(101, .left), move(102, .left)].enumerated() {
            sent += window.add(input, time: UInt32(100 + index)).count
        }
        #expect(sent == 64)
        #expect(window.unanswered == 67)

        let room = window.done(through: 64)
        let next = try #require(room)
        #expect(try inputs(next) == [move(101), move(101, .left), move(102, .left)])
        #expect(try ViewerMessage.decode(next[0]) == .input(milliseconds: 101, move(101)))
    }

    @Test func longTextWaitsForRoom() throws {
        var window = InputWindow()
        let text = ScreenInput.text(String(repeating: "a", count: ScreenWire.maximumText))
        var sent = 0
        for index in 0..<10 { sent += window.add(text, time: UInt32(index)).count }
        #expect(sent == 7)
        let next = window.done(through: 1)
        let tooMany = window.done(through: 9)
        #expect(next?.count == 1 && tooMany == nil)
    }

    @Test func whatWaitsGoesNowhereAfterADrop() throws {
        var window = InputWindow()
        for index in 0..<70 { _ = window.add(.key(usage: 4, isDown: index % 2 == 0), time: 0) }
        let dropped = window.drop()
        #expect(dropped == 6)
        let next = window.done(through: 64)
        #expect(next == [])
        #expect(window.unanswered == 0)
    }

    @Test func whatTheMachineHasDownIsLetGoAfterADrop() throws {
        var window = InputWindow()
        for _ in 0..<61 { _ = window.add(.scroll(dx: 0, dy: 1), time: 0) }
        _ = window.add(.key(usage: 4, isDown: true), time: 0)
        _ = window.add(.key(usage: 5, isDown: true), time: 0)
        _ = window.add(move(9, .left), time: 0)
        // These wait, and the machine never hears of them.
        _ = window.add(.key(usage: 5, isDown: false), time: 0)
        _ = window.add(move(20), time: 0)
        _ = window.add(.key(usage: 6, isDown: true), time: 0)
        let dropped = window.drop()
        #expect(dropped == 3)
        let none = window.letGo(time: 7)
        #expect(none.isEmpty)
        let next = window.done(through: 64)
        #expect(
            try inputs(try #require(next)) == [.key(usage: 5, isDown: false), .key(usage: 4, isDown: false), move(9)])
        let again = window.letGo(time: 8)
        #expect(again.isEmpty)
    }

    @Test func anInputMethodThatReplacesLettersSendsDeleteAndText() {
        var typed = TypedText()
        var inputs = typed.change(to: "tieng")
        #expect(inputs == [.text("tieng")])
        // As Telex does after "tieengs".
        inputs = typed.change(to: "tiếng")
        #expect(
            inputs == (0..<3).flatMap { _ in ScreenInput.tapping(KeyUsage.delete) } + [.text("ếng")])
        inputs = typed.change(to: "tiếng\n")
        #expect(inputs == ScreenInput.tapping(KeyUsage.return))
        #expect(typed.isDone)
        typed.reset()
        inputs = typed.change(to: "")
        #expect(inputs == [])
        // One letter in both forms.
        inputs = typed.change(to: "e\u{0301}")
        #expect(inputs == [.text("\u{00E9}")])
        inputs = typed.change(to: "\u{00E9}")
        #expect(inputs == [])
    }

    @Test func charactersHaveTheirKeys() {
        #expect(KeyUsage.keys(for: "c") == [0x06])
        #expect(KeyUsage.keys(for: "C") == [KeyUsage.shift, 0x06])
        #expect(KeyUsage.keys(for: "0") == [0x27])
        #expect(KeyUsage.keys(for: "?") == [KeyUsage.shift, 0x38])
        #expect(KeyUsage.keys(for: "ế") == nil)
        #expect(KeyUsage.function(1) == 0x3A && KeyUsage.function(12) == 0x45)
    }
}
