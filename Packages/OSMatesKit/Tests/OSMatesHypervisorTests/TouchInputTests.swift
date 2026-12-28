import Foundation
import OSMatesApplication
import OSMatesDomain
import OSMatesTesting
import Synchronization
import Testing

@testable import OSMatesHypervisor

@Suite(.timeLimit(.minutes(1))) struct TouchInputTests {
    static let size = (width: 1000, height: 2000)
    static let sizes: TouchInput.Sizes = [0: size, 1: (500, 500)]

    let screens = (0..<2).map { index in
        InputDriver<VirtioTouchscreen> { driver in
            let sender = driver.interruptSender
            return VirtioTouchscreen(
                memory: driver.memory, index: index, width: index == 0 ? size.width : 500,
                height: index == 0 ? size.height : 500, interruptLine: sender.line, sendMessage: sender.message)
        }
    }
    let keyboard = InputDriver<VirtioKeyboard> { driver in
        let sender = driver.interruptSender
        return VirtioKeyboard(memory: driver.memory, interruptLine: sender.line, sendMessage: sender.message)
    }

    // What a guest makes of the events: the places of each touch in order, and whether it went up.
    struct Touch: Equatable {
        var places: [[Int32]] = []
        var isUp = false
    }

    init() {
        for screen in screens { screen.start() }
        keyboard.start()
    }

    func perform(_ actions: [InputAction], deadline: InputDeadline? = nil) async throws {
        try await input().perform(actions, sizes: Self.sizes, deadline: deadline)
    }

    // Every pause runs `during` with its number.
    func input(during: @escaping @Sendable (Int) throws -> Void = { _ in }) -> TouchInput {
        let count = Mutex(0)
        return TouchInput(screens: screens.map(\.device), keyboard: keyboard.device) { _ in
            let index = count.withLock { count in
                defer { count += 1 }
                return count
            }
            try during(index)
        }
    }

    func touches(on screen: Int = 0) -> [Touch] {
        var (touches, open): ([Touch], [Int32: Int]) = ([], [:])
        var (slot, place): (Int32, [Int32: [Int32]]) = (0, [:])
        var events: [LinuxInputEvent] = []
        while true {
            let more = screens[screen].events()
            guard !more.isEmpty else { break }
            events += more
        }
        var moved: Set<Int32> = []
        for event in events {
            switch (event.type, event.code) {
            case (3, 0x2F): slot = event.value
            case (3, 0x39) where event.value < 0:
                if let index = open.removeValue(forKey: slot) { touches[index].isUp = true }
            case (3, 0x39):
                open[slot] = touches.count
                touches.append(Touch())
            case (3, 0x35), (3, 0x36):
                place[slot, default: [0, 0]][event.code == 0x35 ? 0 : 1] = event.value
                moved.insert(slot)
            case (0, _):
                for slot in moved.sorted() {
                    if let index = open[slot], let place = place[slot] { touches[index].places.append(place) }
                }
                moved = []
            default: break
            }
        }
        return touches
    }

    func keys() -> [String] {
        keyboard.events().filter { $0.type == 1 }.map { "\($0.code) \($0.value == 1 ? "down" : "up")" }
    }

    @Test func aClickIsATap() async throws {
        let input = input()
        try await input.perform(
            [.click(at: DisplayPoint(x: 10, y: 20), button: .left, count: 2, modifiers: [.shift])], sizes: Self.sizes)
        #expect(touches() == [Touch(places: [[10, 20]], isUp: true), Touch(places: [[10, 20]], isUp: true)])
        #expect(keys() == ["42 down", "42 up"])
        #expect(input.pointer == DisplayPoint(x: 10, y: 20))
    }

    @Test func androidsButtonsAreKeys() async throws {
        let buttons = [Key.androidBack, .androidHome, .androidRecents]
        try await input().perform(buttons.map { .press(Keystroke($0)) }, sizes: Self.sizes)
        #expect(keys() == ["158 down", "158 up", "172 down", "172 up", "580 down", "580 up"])
    }

    // Android's power menu needs the button held; the window's button never is.
    @Test func powerIsATapFarFromALongPress() async throws {
        let longest = Mutex(Duration.zero)
        let input = TouchInput(screens: screens.map(\.device), keyboard: keyboard.device) { pause in
            longest.withLock { $0 = max($0, pause) }
        }
        try await input.perform([.press(SendKeys.androidPower.keystroke)], sizes: Self.sizes)
        #expect(keys() == ["116 down", "116 up"])
        #expect(longest.withLock { $0 } < .milliseconds(250))
    }

    @Test func aRightClickIsALongPress() async throws {
        let longest = Mutex(Duration.zero)
        let input = TouchInput(screens: screens.map(\.device), keyboard: keyboard.device) { pause in
            longest.withLock { $0 = max($0, pause) }
        }
        try await input.perform(
            [.click(at: DisplayPoint(x: 1, y: 1), button: .right, count: 1, modifiers: [])], sizes: Self.sizes)
        #expect(longest.withLock { $0 } >= .milliseconds(500))
        #expect(touches() == [Touch(places: [[1, 1]], isUp: true)])
    }

    @Test func aButtonIsOneFingerAndAMoveWithoutOneIsNothing() async throws {
        let input = input()
        try await input.perform([.move(to: DisplayPoint(x: 5, y: 5))], sizes: Self.sizes)
        #expect(touches() == [])
        try await input.perform(
            [
                .buttonDown(.left, at: DisplayPoint(x: 5, y: 5)), .buttonDown(.right, at: DisplayPoint(x: 5, y: 5)),
                .move(to: DisplayPoint(x: 6, y: 5)), .buttonUp(.right, at: DisplayPoint(x: 6, y: 5)),
                .move(to: DisplayPoint(x: 7, y: 5)), .buttonUp(.left, at: DisplayPoint(x: 9999, y: 5)),
            ], sizes: Self.sizes)
        #expect(touches() == [Touch(places: [[5, 5], [6, 5], [7, 5]], isUp: true)])
    }

    @Test func buttonsAFingerHasNotAreRefused() async throws {
        for action: InputAction in [
            .click(at: DisplayPoint(x: 1, y: 1), button: .middle, count: 1, modifiers: []),
            .buttonDown(.back, at: DisplayPoint(x: 1, y: 1)),
            .drag(path: [DisplayPoint(x: 1, y: 1), DisplayPoint(x: 2, y: 2)], button: .forward, modifiers: []),
        ] {
            await #expect(throws: InputError.self) { try await perform([action]) }
        }
        #expect(touches() == [])
    }

    @Test func aDragMovesAStepAtATime() async throws {
        try await perform([
            .drag(path: [DisplayPoint(x: 0, y: 0), DisplayPoint(x: 80, y: 160)], button: .left, modifiers: [])
        ])
        let touch = try #require(touches().first)
        #expect(touch.places.count == 9 && touch.places.first == [0, 0] && touch.places.last == [80, 160])
        #expect(touch.places[4] == [40, 80] && touch.isUp)
    }

    // A cancelled or failed action leaves no finger and no key down.
    @Test func aCancelledDragLifts() async {
        let input = input { if $0 == 5 { throw CancellationError() } }
        await #expect(throws: CancellationError.self) {
            try await input.perform(
                [
                    .drag(
                        path: [DisplayPoint(x: 0, y: 0), DisplayPoint(x: 80, y: 80)], button: .left,
                        modifiers: [.control])
                ], sizes: Self.sizes)
        }
        #expect(touches().map(\.isUp) == [true])
        #expect(keys() == ["29 down", "29 up"])
    }

    // Scrolling down moves the content up, as the finger does.
    @Test func aScrollIsASwipe() async throws {
        try await perform([.scroll(at: DisplayPoint(x: 500, y: 1000), deltaX: 0, deltaY: 3, modifiers: [])])
        let touch = try #require(touches().first)
        #expect(touch.places.first == [500, 1000] && touch.places.last == [500, 700] && touch.isUp)
    }

    @Test func swipesStayOffTheEdges() {
        let far = TouchInput.swipes(
            from: DisplayPoint(x: 3, y: 1999), by: (x: 0, y: -4000), width: 1000, height: 2000)
        #expect(far.count == 3 && Set(far).count == 1)
        #expect(far.flatMap(\.self).allSatisfy { (199...1801).contains($0.y) && $0.x == 3 })
        let down = TouchInput.swipes(from: DisplayPoint(x: 3, y: 1999), by: (x: 0, y: 300), width: 1000, height: 2000)
        #expect(down == [[DisplayPoint(x: 3, y: 1500), DisplayPoint(x: 3, y: 1800)]])
        let short = TouchInput.swipes(from: DisplayPoint(x: 500, y: 500), by: (x: 1, y: 0), width: 1000, height: 2000)
        #expect(short == [[DisplayPoint(x: 500, y: 500), DisplayPoint(x: 548, y: 500)]], "past a tap")
        #expect(TouchInput.swipes(from: DisplayPoint(x: 0, y: 0), by: (x: 0, y: 0), width: 10, height: 10) == [])
        for swipe in TouchInput.swipes(from: DisplayPoint(x: 0, y: 0), by: (x: 500, y: 500), width: 1, height: 1) {
            #expect(swipe.allSatisfy { $0.x == 0 && $0.y == 0 })
        }
    }

    @Test func gesturesTouchBesideTheButtonsFinger() async throws {
        let input = input()
        try await input.perform([.buttonDown(.left, at: DisplayPoint(x: 1, y: 1))], sizes: Self.sizes)
        try input.touch([DisplayPoint(x: 2, y: 2), DisplayPoint(x: 3, y: 3)], sizes: Self.sizes)
        try input.touch([], sizes: Self.sizes)
        #expect(touches().map(\.isUp) == [false, true, true])
        #expect(throws: InputError.self) { try input.touch([DisplayPoint(x: 1000, y: 0)], sizes: Self.sizes) }
    }

    @Test func eachDisplayHasItsOwnScreen() async throws {
        let input = input()
        try await input.perform(
            [
                .buttonDown(.left, at: DisplayPoint(x: 400, y: 1, display: 1)),
                .move(to: DisplayPoint(x: 9, y: 9)), .buttonUp(.left, at: DisplayPoint(x: 9, y: 9)),
            ], sizes: Self.sizes)
        #expect(touches() == [])
        #expect(touches(on: 1) == [Touch(places: [[400, 1]], isUp: true)], "a finger stays on its display")
        await #expect(throws: InputError.displayNotShown(2)) {
            try await input.perform([.move(to: DisplayPoint(x: 1, y: 1, display: 2))], sizes: Self.sizes)
        }
        await #expect(throws: InputError.displayNotShown(1)) {
            try await input.perform(
                [.move(to: DisplayPoint(x: 1, y: 1, display: 1))], sizes: [0: Self.size])
        }
    }

    @Test func typesOnTheKeyboard() async throws {
        try await perform([.type("aB"), .press(Keystroke(.return, modifiers: [.control]))])
        #expect(
            keys() == [
                "30 down", "30 up", "42 down", "48 down", "48 up", "42 up", "29 down", "28 down", "28 up", "29 up",
            ])
        await #expect(throws: HypervisorError.self) { try await perform([.paste("x")]) }
    }

    @Test func releasesEverythingHeld() async throws {
        let input = input()
        try await input.perform(
            [.keyDown(.shift), .keyDown(.a), .buttonDown(.left, at: DisplayPoint(x: 1, y: 1))], sizes: Self.sizes)
        try input.touch([DisplayPoint(x: 2, y: 2)], sizes: Self.sizes)
        _ = keys()
        input.releaseAll()
        #expect(touches().map(\.isUp) == [true, true])
        #expect(keys() == ["30 up", "42 up"])
    }

    // MARK: - A turned screen (ADR-0296)

    static let turnedSizes: TouchInput.Sizes = [0: (size.height, size.width)]

    @Test func aTapOnATurnedScreenLandsUnderThePicture() async throws {
        let input = input()
        input.turn(to: .quarter)
        input.displayShows(width: Self.size.height, height: Self.size.width)
        try await input.perform(
            [.click(at: DisplayPoint(x: 1500, y: 20), button: .left, count: 1, modifiers: [])], sizes: Self.turnedSizes)
        #expect(touches() == [Touch(places: [[979, 1500]], isUp: true)])
        #expect(input.pointer == DisplayPoint(x: 1500, y: 20))
    }

    @Test func aTurnLiftsTheFingerAndEndsTheDrag() async throws {
        let turner = Mutex<TouchInput?>(nil)
        let input = input { step in if step == 3 { turner.withLock { $0?.turn(to: .quarter) } } }
        turner.withLock { $0 = input }
        let path = [DisplayPoint(x: 100, y: 100), DisplayPoint(x: 100, y: 900)]
        await #expect(throws: InputError.screenTurned) {
            try await input.perform(
                [
                    .drag(path: path, button: .left, modifiers: []),
                    .click(at: path[0], button: .left, count: 1, modifiers: []),
                ], sizes: Self.sizes)
        }
        let made = touches()
        #expect(made.count == 1 && made[0].isUp && made[0].places.allSatisfy { $0[0] == 100 && $0[1] < 900 })
        // Sizes read before the turn are of the picture before it.
        await #expect(throws: InputError.screenTurned) {
            try await input.perform(
                [.click(at: path[0], button: .left, count: 1, modifiers: [])], sizes: Self.sizes, turns: input.turns - 1
            )
        }
        #expect(touches().isEmpty)
    }

    // The window sends each step by itself: the finger is up, and the button's own release is nothing more.
    @Test func aHeldButtonIsOverWhenTheScreenTurns() async throws {
        let input = input()
        try await input.perform([.buttonDown(.left, at: DisplayPoint(x: 5, y: 5))], sizes: Self.sizes)
        input.turn(to: .half)
        for action: InputAction in [
            .move(to: DisplayPoint(x: 9, y: 9)), .buttonUp(.left, at: DisplayPoint(x: 9, y: 9)),
        ] {
            try await input.perform([action], sizes: Self.sizes)
        }
        #expect(touches() == [Touch(places: [[5, 5]], isUp: true)])
    }

    @Test func aGesturesFingersStayUpUntilItsNext() throws {
        let input = input()
        try input.touch([DisplayPoint(x: 5, y: 5)], sizes: Self.sizes)
        input.turn(to: .half)
        try input.touch([DisplayPoint(x: 6, y: 6)], sizes: Self.sizes)
        #expect(touches() == [Touch(places: [[5, 5]], isUp: true)])
        try input.touch([], sizes: Self.sizes)
        try input.touch([DisplayPoint(x: 6, y: 6)], sizes: Self.sizes)
        #expect(touches() == [Touch(places: [[993, 1993]])])
    }

    // A view that ended moves nothing more, and what it held still goes up.
    @Test func aClosedGateTakesNoPress() async throws {
        let gate = ViewInputGate()
        let deadline = gate.deadline(at: .now + .seconds(10))
        let input = input()
        let point = DisplayPoint(x: 1, y: 1)
        try await input.perform([.buttonDown(.left, at: point)], sizes: Self.sizes, deadline: deadline)
        gate.close()
        for action: InputAction in [.move(to: DisplayPoint(x: 9, y: 9)), .keyDown(.a), .buttonDown(.left, at: point)] {
            await #expect(throws: InputError.inputExpired) {
                try await input.perform([action], sizes: Self.sizes, deadline: deadline)
            }
        }
        try await input.perform([.buttonUp(.left, at: point)], sizes: Self.sizes, deadline: deadline)
        #expect(touches() == [Touch(places: [[1, 1]], isUp: true)])
        #expect(keys() == [])
    }
}

@Suite struct TouchGesturesTests {
    static let middle = DisplayPoint(x: 500, y: 500)

    func take(
        _ gestures: inout TouchGestures, _ kind: TouchGestures.Kind, _ phase: TouchGestures.Phase,
        _ motion: TouchGestures.Motion = TouchGestures.Motion(), at point: DisplayPoint = middle
    ) -> [[DisplayPoint]] {
        gestures.take(kind, phase, motion, at: point, width: 1000, height: 1000)
    }

    @Test func aScrollMovesTwoFingersTogether() {
        var gestures = TouchGestures()
        #expect(take(&gestures, .scroll, .began) == [], "no finger before it moves")
        let steps = take(&gestures, .scroll, .changed, TouchGestures.Motion(y: 30))
        #expect(
            steps == [
                [DisplayPoint(x: 550, y: 500), DisplayPoint(x: 450, y: 500)],
                [DisplayPoint(x: 550, y: 530), DisplayPoint(x: 450, y: 530)],
            ])
        #expect(take(&gestures, .scroll, .ended) == [[]])
        #expect(take(&gestures, .scroll, .changed, TouchGestures.Motion(y: 5)) == [], "momentum after the end")
    }

    @Test func aPinchSpreadsAndARotationTurns() {
        func distance(_ points: [DisplayPoint]) -> Double {
            hypot(Double(points[0].x - points[1].x), Double(points[0].y - points[1].y))
        }
        var gestures = TouchGestures()
        let out = take(&gestures, .pinch, .began, TouchGestures.Motion(spread: 1.5))
        #expect(out.count == 2 && abs(distance(out[1]) / distance(out[0]) - 1.5) < 0.02)
        let turned = take(&gestures, .rotation, .began, TouchGestures.Motion(turn: .pi / 4))
        #expect(turned.count == 1 && turned[0][0].y == turned[0][1].y, "from a slant to level")
        #expect(take(&gestures, .pinch, .ended) == [], "the rotation holds the fingers")
        #expect(take(&gestures, .rotation, .ended) == [[]])
    }

    @Test func fingersLiftAndStartOverAtTheEdge() {
        var gestures = TouchGestures()
        _ = take(&gestures, .scroll, .began, TouchGestures.Motion(y: -400))
        let over = take(&gestures, .scroll, .changed, TouchGestures.Motion(y: -200))
        #expect(over.count == 3 && over[0] == [] && over[1][0].y == 500 && over[2][0].y == 300)
    }

    @Test func fingersStayOnTheDisplay() {
        var gestures = TouchGestures()
        var steps = take(&gestures, .pinch, .began, at: DisplayPoint(x: 0, y: 999))
        for (kind, motion) in [
            (TouchGestures.Kind.pinch, TouchGestures.Motion(spread: 9)), (.pinch, TouchGestures.Motion(spread: 0.01)),
            (.pinch, TouchGestures.Motion(spread: -1)), (.pinch, TouchGestures.Motion(x: 1e9, y: -1e9)),
        ] {
            steps += take(&gestures, kind, .changed, motion, at: DisplayPoint(x: 0, y: 999))
        }
        #expect(!steps.isEmpty)
        #expect(steps.flatMap(\.self).allSatisfy { (0..<1000).contains($0.x) && (0..<1000).contains($0.y) })
        #expect(gestures.end() == [[]] && gestures.end() == [])
        #expect(gestures.take(.scroll, .began, TouchGestures.Motion(x: 1), at: Self.middle, width: 0, height: 0) == [])
    }
}
