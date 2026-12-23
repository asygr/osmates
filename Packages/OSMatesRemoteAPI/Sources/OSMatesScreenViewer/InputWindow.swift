import Foundation
import OSMatesScreenWire

// A burst that a slow machine can't take at once would break the Mac's limits and end the view.
struct InputWindow {
    private struct Item {
        var input: ScreenInput
        // The event's own, also when it goes later: the Mac decides whether it is too old.
        var time: UInt32
        var isMove: Bool
        var message: ViewerMessage { .input(milliseconds: time, input) }
    }

    private struct Sent {
        var bytes: Int
        var time: UInt32
    }

    private var waiting: ArraySlice<Item> = []
    private var onTheWay: ArraySlice<Sent> = []
    private var bytes = 0
    private var done: UInt32 = 0
    private var buttons: PointerButtons = []
    // What the machine has down by the messages sent, whatever waits or was dropped here.
    private var heldKeys: [UInt16] = []
    private var lastPointer: ScreenInput?

    var unanswered: Int { onTheWay.count + waiting.count }
    var oldest: UInt32? { onTheWay.first?.time }

    // The messages to send now.
    mutating func add(_ input: ScreenInput, time: UInt32) -> [Data] {
        let isMove = input.buttons == buttons
        buttons = input.buttons ?? buttons
        if isMove, let last = waiting.last, last.isMove, let merged = input.merged(after: last.input) {
            waiting[waiting.endIndex - 1].input = merged
            // A sum is as old as its older half.
            if case .pointer = input { waiting[waiting.endIndex - 1].time = time }
        } else {
            waiting.append(Item(input: input, time: time, isMove: isMove))
        }
        return room()
    }

    // Nil when the Mac says it took more than was sent.
    mutating func done(through: UInt32) -> [Data]? {
        let count = Int(through &- done)
        guard count <= onTheWay.count else { return nil }
        done = through
        bytes -= onTheWay.prefix(count).reduce(0) { $0 + $1.bytes }
        onTheWay.removeFirst(count)
        return room()
    }

    // What waits here never goes. How many that were.
    @discardableResult
    mutating func drop() -> Int {
        defer {
            waiting = []
            buttons = lastPointer?.buttons ?? []
        }
        return waiting.count
    }

    // The messages that let go of what the machine still has down, as an up can be among what was dropped.
    mutating func letGo(time: UInt32) -> [Data] {
        var ups = heldKeys.reversed().map { ScreenInput.key(usage: $0, isDown: false) }
        if case .pointer(let display, let buttons, let x, let y)? = lastPointer, !buttons.isEmpty {
            ups.append(.pointer(display: display, buttons: [], x: x, y: y))
        }
        return ups.flatMap { add($0, time: time) }
    }

    // The Mac let go of everything itself.
    mutating func forgetHeld() {
        heldKeys = []
        lastPointer = nil
        buttons = []
    }

    private mutating func room() -> [Data] {
        var made: [Data] = []
        while let next = waiting.first, onTheWay.count < ScreenWire.maximumUnansweredInputs {
            // Text no guest takes is left out. The Mac counts what it gets.
            guard let message = try? next.message.encoded() else {
                waiting.removeFirst()
                continue
            }
            guard bytes + message.count <= ScreenWire.maximumUnansweredBytes else { break }
            waiting.removeFirst()
            onTheWay.append(Sent(bytes: message.count, time: next.time))
            bytes += message.count
            note(next.input)
            made.append(message)
        }
        return made
    }

    private mutating func note(_ sent: ScreenInput) {
        switch sent {
        case .key(let usage, let isDown):
            heldKeys.removeAll { $0 == usage }
            if isDown { heldKeys.append(usage) }
        case .pointer: lastPointer = sent
        case .pointerRelative, .scroll, .text: break
        }
    }
}
