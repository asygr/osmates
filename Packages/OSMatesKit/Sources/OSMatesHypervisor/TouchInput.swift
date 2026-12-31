import Foundation
import OSMatesApplication
import OSMatesDomain
import Synchronization

// What input actions and the window's gestures become on virtio touchscreens and the virtio keyboard, as USBInput's
// reports on the USB devices (ADR-0295): a button is one finger, a move with none down is nothing the guest sees, and
// the wheel is a swipe. Callers take turns, as the runner's do; `releaseAll` doesn't wait for one.
final class TouchInput: Sendable {
    // As Android tells touches apart: a tap from a long press at 400 ms or 500 ms, two taps from a bounce at 40 ms, and
    // a finger that rested from a fling at 40 ms.
    enum Pace {
        static let tap = Duration.milliseconds(50)
        static let betweenTaps = Duration.milliseconds(80)
        static let longPress = Duration.milliseconds(600)
        static let step = Duration.milliseconds(16)
        static let rest = Duration.milliseconds(60)
    }
    // The least travel of a swipe, past what Android takes for a tap.
    static let leastTravel = 48.0
    // A swipe keeps off the edges, whose swipes are the system's.
    static let margin = 0.1

    let screens: [VirtioTouchscreen]
    let keyboard: VirtioKeyboard
    private let held = Mutex(Held())
    private let pause: @Sendable (Duration) async throws -> Void

    private struct Held {
        var keys: Set<UInt16> = []
        var buttons: Set<MouseButton> = []
        // The buttons' finger, in the first slot, and the gesture's, in those after it.
        var finger: DisplayPoint?
        var gesture: [DisplayPoint] = []
        // The screen turned under the gesture, whose fingers stay up until it ends.
        var isGestureOver = false
        var pointer: DisplayPoint?
        // Display 0's, whose points are the upright picture's and the touchscreen's are not (ADR-0296).
        var turn = ScreenTurn.none
        var turns = 0
    }

    init(
        screens: [VirtioTouchscreen], keyboard: VirtioKeyboard,
        pause: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) {
        self.screens = screens
        self.keyboard = keyboard
        self.pause = pause
    }

    typealias Sizes = [Int: (width: Int, height: Int)]

    // The displays' sizes, and the turns of the screen when they were read.
    private struct Glass {
        var sizes: Sizes
        var turns: Int
    }

    var pointer: DisplayPoint? {
        held.withLock { $0.pointer }
    }

    // Display 0 took another size: a finger counts anew where it is next, and the next driver reads the size.
    func displayShows(width: Int, height: Int) {
        let size = held.withLock { held in
            held.pointer = nil
            return held.turn.turned((width, height))
        }
        screens.first?.resize(width: size.width, height: size.height)
    }

    // How often the screen turned, to be read before the sizes given with it.
    var turns: Int {
        held.withLock { $0.turns }
    }

    // The fingers go up where they are, before the same points are elsewhere.
    func turn(to turn: ScreenTurn) {
        held.withLock { held in
            guard turn != held.turn else { return }
            held = Held(
                keys: held.keys, isGestureOver: held.isGestureOver || !held.gesture.isEmpty, turn: turn,
                turns: held.turns + 1)
            for screen in screens { screen.releaseAll() }
        }
    }

    // `sizes` has each display's current size, which the points are in, read when the screen had turned `turns` times.
    func perform(_ actions: [InputAction], sizes: Sizes, turns: Int? = nil, deadline: InputDeadline? = nil) async throws
    {
        let glass = Glass(sizes: sizes, turns: turns ?? self.turns)
        let typing = USBInput.Typing(actions)
        typing.deadline = deadline
        for action in actions {
            try await send(action, glass, typing)
        }
    }

    // A gesture's fingers, all of them each time; none lifts them.
    func touch(_ points: [DisplayPoint], sizes: Sizes) throws {
        for point in points {
            try check(point, sizes)
        }
        try place(Glass(sizes: sizes, turns: turns)) { held in
            if points.isEmpty { held.isGestureOver = false }
            held.gesture = held.isGestureOver ? [] : Array(points.prefix(VirtioTouchscreen.fingers - 1))
        }
    }

    func releaseAll() {
        held.withLock { held in
            held = Held(
                isGestureOver: held.isGestureOver, pointer: held.pointer, turn: held.turn, turns: held.turns)
            for screen in screens {
                screen.releaseAll()
            }
            keyboard.releaseAll()
        }
    }

    private func check(_ point: DisplayPoint, _ sizes: Sizes) throws {
        guard screens.indices.contains(point.display), let size = sizes[point.display] else {
            throw InputError.displayNotShown(point.display)
        }
        guard (0..<size.width).contains(point.x), (0..<size.height).contains(point.y) else {
            throw InputError.pointOutsideDisplay(point, width: size.width, height: size.height)
        }
    }

    private func send(_ action: InputAction, _ glass: Glass, _ typing: USBInput.Typing) async throws {
        // A finger goes up wherever its button does, also on a display that shrank or left.
        if case .buttonUp(let button, let point) = action {
            return lift(glass) { held in
                held.buttons.remove(button)
                held.pointer = point
            }
        }
        for point in action.points {
            try check(point, glass.sizes)
        }
        switch action {
        case .press(let keystroke):
            try await holding(KeyModifier.allCases.filter(keystroke.modifiers.contains).map(\.key), typing) {
                try await press(keystroke.key, typing)
            }
        case .keyDown(let key):
            try await set(key, isDown: true, typing)
            typing.pressed += 1
        case .keyUp(let key):
            try await set(key, isDown: false, typing)
        case .type(let text):
            try await type(try USKeyboardLayout.runs(typing: text), typing)
        case .keystrokes(let runs):
            try await type(runs, typing)
        case .paste:
            throw HypervisorError.unsupported("pasting without the guest agent")
        case .move(let point):
            try Self.admit(typing.deadline) { try move(to: point, glass) }
        case .buttonDown(let button, let point):
            try Self.check(button)
            try Self.admit(typing.deadline) {
                try place(glass) { held in
                    held.buttons.insert(button)
                    held.finger = held.finger ?? point
                    held.pointer = point
                }
            }
        case .buttonUp:
            break
        case .click(let point, let button, let count, let modifiers):
            try Self.check(button)
            try await holding(KeyModifier.allCases.filter(modifiers.contains).map(\.key), typing) {
                for tap in 0..<count {
                    if tap > 0 { try await pause(Pace.betweenTaps) }
                    try await holding(point, glass, typing) {
                        try await pause(button == .right ? Pace.longPress : Pace.tap)
                    }
                }
            }
        case .drag(let path, let button, let modifiers):
            try Self.check(button)
            try await holding(KeyModifier.allCases.filter(modifiers.contains).map(\.key), typing) {
                try await drag(path, glass, typing)
            }
        case .scroll(let point, let deltaX, let deltaY, let modifiers):
            guard let size = glass.sizes[point.display] else { return }
            let travel = (x: -deltaX * InputAction.pixelsPerNotch, y: -deltaY * InputAction.pixelsPerNotch)
            try await holding(KeyModifier.allCases.filter(modifiers.contains).map(\.key), typing) {
                for swipe in Self.swipes(from: point, by: travel, width: size.width, height: size.height) {
                    try await drag(swipe, glass, typing)
                }
            }
        }
    }

    // MARK: - The machine's life

    func stop() {
        for device in devices { device.stop() }
    }

    func quiesce() {
        for device in devices { device.quiesce() }
    }

    func resume() {
        for device in devices { device.resume() }
    }

    private var devices: [VirtioInput] { screens + [keyboard] }

    // MARK: - Fingers

    private static func check(_ button: MouseButton) throws {
        guard button == .left || button == .right else { throw InputError.unsupportedButton(button) }
    }

    private static func admit(_ deadline: InputDeadline?, _ handOff: () throws -> Void) throws {
        guard let deadline else { return try handOff() }
        guard try deadline.admit(handOff) == .delivered else { throw InputError.inputExpired }
    }

    // A finger stays on the display it went down on.
    private func move(to point: DisplayPoint, _ glass: Glass) throws {
        try place(glass) { held in
            held.pointer = point
            if held.finger?.display == point.display { held.finger = point }
        }
    }

    private func place(_ glass: Glass, _ change: (inout Held) -> Void) throws {
        try held.withLock { held in
            guard held.turns == glass.turns else { throw InputError.screenTurned }
            change(&held)
            touch(held, glass.sizes)
        }
    }

    // The finger goes up once no button holds it, unless the screen's turn lifted it.
    private func lift(_ glass: Glass, _ change: (inout Held) -> Void) {
        held.withLock { held in
            guard held.turns == glass.turns else { return }
            change(&held)
            if held.buttons.isEmpty { held.finger = nil }
            touch(held, glass.sizes)
        }
    }

    private func touch(_ held: Held, _ sizes: Sizes) {
        for (index, screen) in screens.enumerated() {
            let turn = index == 0 ? held.turn : .none
            let size = turn.turned(sizes[index] ?? (0, 0))
            var places: [Int: (x: Int, y: Int)] = [:]
            for (slot, point) in ([held.finger] + held.gesture).enumerated() {
                if let point, point.display == index { places[slot] = turn.place(x: point.x, y: point.y, on: size) }
            }
            screen.touch(places, width: size.width, height: size.height)
        }
    }

    // One finger down around `body`, which goes up however it ends.
    private func holding(
        _ point: DisplayPoint, _ glass: Glass, _ typing: USBInput.Typing, _ body: () async throws -> Void
    ) async throws {
        try Self.admit(typing.deadline) {
            try place(glass) { held in
                held.finger = point
                held.pointer = point
            }
        }
        defer { lift(glass) { $0.finger = nil } }
        try await body()
    }

    // The finger rests where it ends, so that the guest doesn't fling on.
    private func drag(_ path: [DisplayPoint], _ glass: Glass, _ typing: USBInput.Typing) async throws {
        guard let first = path.first else { return }
        try await holding(first, glass, typing) {
            for (start, end) in zip(path, path.dropFirst()) {
                for step in 1...USBInput.dragSteps {
                    try await pause(Pace.step)
                    let fraction = Double(step) / Double(USBInput.dragSteps)
                    let point = DisplayPoint(
                        x: start.x + Int((Double(end.x - start.x) * fraction).rounded()),
                        y: start.y + Int((Double(end.y - start.y) * fraction).rounded()), display: start.display)
                    try Self.admit(typing.deadline) { try move(to: point, glass) }
                }
            }
            try await pause(Pace.rest)
        }
    }

    // The swipes of a finger that travels `travel` pixels in all, each as long as the display has room for.
    static func swipes(from point: DisplayPoint, by travel: (x: Double, y: Double), width: Int, height: Int)
        -> [[DisplayPoint]]
    {
        let distance = (travel.x * travel.x + travel.y * travel.y).squareRoot()
        guard distance > 0, distance.isFinite else { return [] }
        let stretch = max(1, leastTravel / distance)
        let whole = (x: travel.x * stretch, y: travel.y * stretch)
        let room = { (size: Int) in max(1, Double(size) * (1 - 2 * margin)) }
        let count = max(1, (abs(whole.x) / room(width)).rounded(.up), (abs(whole.y) / room(height)).rounded(.up))
        let each = (x: whole.x / count, y: whole.y / count)
        let start = (
            x: fitted(Double(point.x), travelling: each.x, size: width),
            y: fitted(Double(point.y), travelling: each.y, size: height)
        )
        let pixel = { (place: Double, size: Int) in min(max(Int(place.rounded()), 0), size - 1) }
        let swipe = [
            DisplayPoint(x: pixel(start.x, width), y: pixel(start.y, height), display: point.display),
            DisplayPoint(
                x: pixel(start.x + each.x, width), y: pixel(start.y + each.y, height), display: point.display),
        ]
        return Array(repeating: swipe, count: Int(count))
    }

    // Where along one axis a swipe starts: the point, or as near as keeps both of its ends off the edges.
    private static func fitted(_ place: Double, travelling travel: Double, size: Int) -> Double {
        guard travel != 0 else { return place }
        let (low, high) = (Double(size) * margin, Double(size) * (1 - margin))
        return travel > 0 ? min(max(place, low), high - travel) : max(min(place, high), low - travel)
    }

    // MARK: - Keys

    private func press(_ key: Key, _ typing: USBInput.Typing) async throws {
        try await set(key, isDown: true, typing)
        typing.pressed += 1
        try await set(key, isDown: false, typing)
    }

    private func type(_ runs: [KeystrokeRun], _ typing: USBInput.Typing) async throws {
        for run in runs {
            try await holding(run.modifiers, typing) {
                for key in run.keys {
                    try await press(key, typing)
                }
            }
        }
    }

    // Modifiers go down in order and up in reverse, those held before stay held, and none stays down after an error.
    private func holding(_ modifiers: [Key], _ typing: USBInput.Typing, _ body: () async throws -> Void) async throws {
        let before = held.withLock { $0.keys }
        let added = modifiers.filter { !before.contains(LinuxKeyCodes.code(of: $0)) }
        defer {
            for key in added.reversed() {
                put(key, isDown: false)
            }
        }
        for key in added {
            try await set(key, isDown: true, typing)
        }
        try await body()
        if !added.isEmpty { try await pause(InputAction.keyInterval) }
    }

    // A key goes down once the guest read those before it, within the request's budget; a key up always goes.
    private func set(_ key: Key, isDown: Bool, _ typing: USBInput.Typing) async throws {
        guard isDown else {
            put(key, isDown: false)
            return try await pause(InputAction.keyInterval)
        }
        let started = ContinuousClock.now
        while keyboard.backlog > 0 {
            guard typing.waited + (ContinuousClock.now - started) <= typing.budget else {
                throw InputError.keysTakenTooSlowly(pressed: typing.pressed, of: typing.presses)
            }
            try await Task.sleep(for: .milliseconds(1))
        }
        typing.waited += ContinuousClock.now - started
        try Self.admit(typing.deadline) { put(key, isDown: true) }
        try await pause(InputAction.keyInterval)
    }

    private func put(_ key: Key, isDown: Bool) {
        let code = LinuxKeyCodes.code(of: key)
        held.withLock { held in
            if isDown { held.keys.insert(code) } else { held.keys.remove(code) }
            keyboard.set(code, isDown: isDown)
        }
    }
}
