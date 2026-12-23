import OSMatesDomain
import OSMatesScreenWire
import Testing

@testable import OSMatesScreen

private let one = ScreenDisplay(id: 0, isPrimary: true, width: 1920, height: 1200)
private let two = ScreenDisplay(id: 1, isPrimary: false, width: 1024, height: 768, x: 1920)

// The viewer's clock is this far ahead, and the way takes 30 ms.
private let ahead: Int64 = 700_000
private let way: Int64 = 30

private struct Desk {
    var gate: ScreenInputs
    var now: Int64 = 1000

    init(takesInput: Bool = true, marks: Bool = true) throws {
        gate = ScreenInputs(displays: [one, two], takesInput: takesInput)
        _ = gate.setViewed(true)
        if marks { try mark() }
    }

    mutating func mark() throws {
        let number = gate.mark(at: now)
        try gate.markSeen(number, viewerTime: time(now + way))
        now += 2 * way
    }

    func time(_ here: Int64) -> UInt32 { UInt32(here + ahead) }

    // Made `age` ms before it arrives.
    mutating func receive(_ input: ScreenInput, age: Int64 = way) throws {
        try gate.receive(input, time: time(now - age), bytes: 12, at: now)
    }

    mutating func drain() throws -> [ScreenInput] {
        var made: [ScreenInput] = []
        while let next = try gate.next(at: now) {
            made.append(next.input)
            gate.taken()
        }
        return made
    }
}

private func pointer(_ buttons: PointerButtons, x: UInt16 = 5, on display: UInt8 = 0) -> ScreenInput {
    .pointer(display: display, buttons: buttons, x: x, y: 5)
}

private let everyKind: [ScreenInput] = [
    .key(usage: 4, isDown: true), .key(usage: 4, isDown: false), .text("rm -r"), .scroll(dx: 0, dy: 120),
    .pointerRelative(buttons: [], dx: 1, dy: 1), pointer(.left),
]

// A viewer's input before the machine: its age, its place in the line, and what it was aimed at.
@Suite struct ScreenInputsTests {
    @Test func inputBeforeTheFirstMarkIsAnsweredCloses() throws {
        var desk = try Desk(marks: false)
        #expect(throws: ScreenInputEnd.malformed) { try desk.receive(.key(usage: 4, isDown: true)) }
        _ = desk.gate.mark(at: 0)
        #expect(throws: ScreenInputEnd.malformed) { try desk.receive(.key(usage: 4, isDown: true)) }
        for number in [0, 2, .max] as [UInt32] {
            #expect(throws: ScreenInputEnd.malformed) { try desk.gate.markSeen(number, viewerTime: 0) }
        }
    }

    @Test func marksAreAnsweredInOrderAndOnce() throws {
        var desk = try Desk()
        let (second, third) = (desk.gate.mark(at: desk.now), desk.gate.mark(at: desk.now + 1))
        #expect(throws: ScreenInputEnd.malformed) { try desk.gate.markSeen(third, viewerTime: desk.time(desk.now)) }
        try desk.gate.markSeen(second, viewerTime: desk.time(desk.now))
        #expect(throws: ScreenInputEnd.malformed) { try desk.gate.markSeen(second, viewerTime: desk.time(desk.now)) }
        try desk.gate.markSeen(third, viewerTime: desk.time(desk.now))
    }

    // The age is up to one way through the network too high, never too low.
    @Test(arguments: everyKind) func onlyInputYoungerThanThreeSecondsArrives(_ input: ScreenInput) throws {
        var desk = try Desk()
        desk.now += 5000
        try desk.receive(input, age: 3000 - way)
        #expect(throws: ScreenInputEnd.tooLate) {
            try desk.receive(input == pointer(.left) ? pointer(.right) : input, age: 3001)
        }
    }

    @Test func aLateMoveIsLeftOutAndCounted() throws {
        var desk = try Desk()
        desk.now += 5000
        try desk.receive(pointer([]), age: 4000)
        #expect(try desk.drain() == [] && desk.gate.doneThrough == 1)
        try desk.receive(pointer([], x: 9))
        #expect(try desk.drain() == [pointer([], x: 9)] && desk.gate.doneThrough == 2)
    }

    // What an answer held back says of the clocks only makes input look older.
    @Test func heldFromTheFirstMessage() throws {
        var desk = try Desk(marks: false)
        let mark = desk.gate.mark(at: 1000)
        desk.now = 9000
        try desk.gate.markSeen(mark, viewerTime: desk.time(1030))
        #expect(throws: ScreenInputEnd.tooLate) { try desk.receive(.text("rm -r"), age: 7900) }
    }

    @Test func theMachineGetsNothingAfterTenSeconds() throws {
        var desk = try Desk()
        try desk.receive(.key(usage: 4, isDown: true))
        try desk.receive(.key(usage: 5, isDown: true))
        let first = try #require(try desk.gate.next(at: desk.now))
        // Its own time and ten seconds, less the way of the mark's answer.
        #expect(first.deadline == desk.now - way + 10_000 - way)
        try desk.gate.check(at: first.deadline)
        #expect(throws: ScreenInputEnd.tooLate) { try desk.gate.check(at: first.deadline + 1) }
        desk.gate.taken()
        #expect(throws: ScreenInputEnd.tooLate) { try desk.gate.next(at: first.deadline + 1) }
    }

    @Test func waitingInputIsLimited() throws {
        var desk = try Desk()
        for index in 0..<128 { try desk.receive(.key(usage: UInt16(4 + index), isDown: true)) }
        #expect(throws: ScreenInputEnd.malformed) { try desk.receive(.key(usage: 4, isDown: false)) }

        desk = try Desk()
        for _ in 0..<16 { try desk.gate.receive(.text("a"), time: desk.time(desk.now), bytes: 1024, at: desk.now) }
        #expect(throws: ScreenInputEnd.malformed) {
            try desk.gate.receive(.text("a"), time: desk.time(desk.now), bytes: 1, at: desk.now)
        }

        desk = try Desk()
        for x in 0..<1000 { try desk.receive(pointer([], x: UInt16(x))) }
        #expect(try desk.drain() == [pointer([], x: 999)] && desk.gate.doneThrough == 1000)
    }

    @Test func aPressKeepsItsPlaceWhenAMoveFollows() throws {
        var desk = try Desk()
        let made = [
            pointer(.left, x: 1), pointer(.left, x: 2), pointer(.left, x: 3), pointer([], x: 4), pointer([], x: 5),
        ]
        for input in made { try desk.receive(input) }
        #expect(try desk.drain() == [made[0], made[2], made[3], made[4]])
        for _ in 0..<3 { try desk.receive(.pointerRelative(buttons: [], dx: 2, dy: -1)) }
        try desk.receive(.pointerRelative(buttons: [], dx: .max, dy: 0))
        #expect(
            try desk.drain()
                == [.pointerRelative(buttons: [], dx: 6, dy: -3), .pointerRelative(buttons: [], dx: .max, dy: 0)])
    }

    @Test func aPressAimedAtAnOlderSizeIsLeftOut() throws {
        var desk = try Desk()
        let small = ScreenDisplay(id: 0, isPrimary: true, width: 800, height: 600)
        try desk.receive(.key(usage: 4, isDown: true))
        try desk.receive(pointer(.left, x: 1))
        #expect(try desk.drain().count == 2)
        // Already waiting when the size changes.
        try desk.receive(pointer([.left, .right], x: 2))
        try desk.receive(.scroll(dx: 0, dy: 120))
        desk.gate.change([small, two])
        // What lets go passes, and the right button doesn't come back while it is held.
        try desk.receive(pointer([.right], x: 3))
        try desk.receive(.key(usage: 4, isDown: false))
        #expect(
            try desk.drain() == [pointer(.left, x: 2), pointer([], x: 3), .key(usage: 4, isDown: false)])
        // The other display kept its size.
        try desk.receive(pointer([], x: 3, on: 1))
        try desk.receive(pointer(.left, x: 3, on: 1))
        #expect(try desk.drain().last == pointer(.left, x: 3, on: 1))

        try desk.receive(pointer([], x: 4))
        desk.gate.sentFrame(7, of: 0, size: ViewPixels(width: 1920, height: 1200))
        desk.gate.sentFrame(8, of: 0, size: ViewPixels(width: 800, height: 600))
        desk.gate.frameDone(7, of: 0, isShown: true)
        try desk.receive(pointer(.left, x: 5))
        #expect(try desk.drain().last == pointer([], x: 5))
        desk.gate.frameDone(8, of: 0, isShown: true)
        try desk.receive(pointer(.left, x: 6))
        #expect(try desk.drain() == [pointer([], x: 6)], "the same press, still held")
        try desk.receive(pointer([], x: 6))
        try desk.receive(pointer(.left, x: 6))
        try desk.receive(.scroll(dx: 0, dy: 120))
        #expect(try desk.drain() == [pointer([], x: 6), pointer(.left, x: 6), .scroll(dx: 0, dy: 120)])
    }

    @Test func aFrameThatWasNotShownSaysNothing() throws {
        var desk = try Desk()
        desk.gate.change([ScreenDisplay(id: 0, isPrimary: true, width: 800, height: 600)])
        desk.gate.sentFrame(1, of: 0, size: ViewPixels(width: 800, height: 600))
        desk.gate.frameDone(1, of: 0, isShown: false)
        try desk.receive(pointer(.left))
        #expect(try desk.drain() == [pointer([])])
    }

    @Test func aDisplayThatWentKeepsItsReleases() throws {
        var desk = try Desk()
        try desk.receive(pointer(.left, on: 1))
        #expect(try desk.drain() == [pointer(.left, on: 1)])
        desk.gate.change([one])
        try desk.receive(pointer([], on: 1))
        try desk.receive(pointer(.right, on: 1))
        #expect(
            try desk.drain()
                == [.pointerRelative(buttons: [], dx: 0, dy: 0), .pointerRelative(buttons: [], dx: 0, dy: 0)])
    }

    @Test func inputDoesNotCountWhileTheMachineTakesNone() throws {
        var desk = try Desk()
        try desk.receive(.key(usage: 0xE3, isDown: true))
        try desk.receive(pointer(.left))
        #expect(try desk.drain().count == 2)
        try desk.receive(.text("waiting"))
        #expect(
            desk.gate.setTakesInput(false, at: desk.now)
                == [.key(usage: 0xE3, isDown: false), .pointerRelative(buttons: [], dx: 0, dy: 0)])
        try desk.receive(.key(usage: 5, isDown: true))
        #expect(try desk.drain() == [] && desk.gate.doneThrough == 4)
        #expect(desk.gate.setTakesInput(true, at: desk.now) == [])
        desk.now += 100
        // Released long ago for the machine, and another's key may be down now.
        try desk.receive(.key(usage: 0xE3, isDown: false))
        try desk.receive(pointer(.left, x: 8))
        #expect(try desk.drain() == [pointer([], x: 8)])
        #expect(desk.gate.setViewed(false) == [])
    }

    private let letters = [4, 5].map { ScreenInput.key(usage: $0, isDown: true) }
    private let nothingDown = [ScreenInput.key(usage: 4, isDown: false)]

    // The first letter is under way in the machine and the rest waits behind it.
    private func deskWithAKeyUnderWay() throws -> Desk {
        var desk = try Desk()
        for input in letters + [.text("later"), pointer(.left)] { try desk.receive(input) }
        #expect(try desk.gate.next(at: desk.now)?.input == letters[0])
        return desk
    }

    @Test func leavingTheScreenLeavesOutWhatWaits() throws {
        var desk = try deskWithAKeyUnderWay()
        #expect(desk.gate.setViewed(false) == nothingDown)
        desk.gate.taken()
        #expect(try desk.drain() == [] && desk.gate.doneThrough == 4)
        try desk.receive(letters[1])
        #expect(try desk.drain() == [] && desk.gate.doneThrough == 5, "no display, no input")
        #expect(desk.gate.setViewed(true) == [])
        // The button that was pressed meanwhile stays out until it is let go.
        try desk.receive(pointer(.left, x: 9))
        try desk.receive(letters[1])
        #expect(try desk.drain() == [pointer([], x: 9), letters[1]])
    }

    @Test func whatWaitedDoesNotLandAfterAnAgentsTurn() throws {
        var desk = try deskWithAKeyUnderWay()
        #expect(desk.gate.setTakesInput(false, at: desk.now) == nothingDown)
        desk.now += 500
        #expect(desk.gate.setTakesInput(true, at: desk.now) == [])
        desk.gate.taken()
        #expect(try desk.drain() == [] && desk.gate.doneThrough == 4)
        // Made during the turn, and still on its way when it ended.
        try desk.receive(.text("late"), age: 200)
        #expect(try desk.drain() == [])
        desk.now += 2 * way
        try desk.receive(.text("now"))
        #expect(try desk.drain() == [.text("now")])
    }

    // Both ways: a viewer's clock that runs fast would make old input look young, a slow one would end the view.
    @Test(arguments: [-0.0002, 0.0002]) func clocksThatDriftForAWorkday(_ drift: Double) throws {
        var desk = try Desk(marks: false)
        func time(_ here: Int64) -> UInt32 { UInt32(here + ahead + Int64(Double(here) * drift)) }
        for _ in 0..<(10 * 360) {
            let number = desk.gate.mark(at: desk.now)
            try desk.gate.markSeen(number, viewerTime: time(desk.now + way))
            desk.now += 10_000
        }
        let input = ScreenInput.text("rm -r")
        try desk.gate.receive(input, time: time(desk.now - 2900), bytes: 12, at: desk.now)
        #expect(throws: ScreenInputEnd.tooLate) {
            try desk.gate.receive(input, time: time(desk.now - 3020), bytes: 12, at: desk.now)
        }
    }

    @Test func nothingIsAimedAtADisplayBetweenTwoSizes() throws {
        var desk = try Desk()
        desk.gate.change([one, two], changing: [0])
        try desk.receive(pointer(.left, x: 3))
        try desk.receive(.key(usage: 4, isDown: true))
        #expect(try desk.drain() == [pointer([], x: 3), .key(usage: 4, isDown: true)])
    }
}
