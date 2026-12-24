import OSMatesApplication
import OSMatesDomain
import OSMatesScreenWire

// A viewer's input as the machine takes it. The viewer's pointer is a state, the machine's devices take presses and
// releases, and a button goes up on the device it went down on.
struct InputSteps {
    private enum Device { case tablet, mouse }

    private static let buttons: [(MouseButton, PointerButtons)] = [
        (.left, .left), (.right, .right), (.middle, .middle), (.back, .back), (.forward, .forward),
    ]
    private static let notch = 120

    private var down: [MouseButton: Device] = [:]
    // Where the viewer's pointer last was on a display.
    private var point: DisplayPoint?
    private var isOnMouse = false
    // What the viewer scrolled and the guest's wheel is too coarse for, in 1/120 of a notch.
    private var unscrolled = (x: 0, y: 0)

    mutating func steps(for input: ScreenInput, on state: ScreenState) -> [ScreenStep] {
        switch input {
        case .key(let usage, let isDown):
            guard let key = KeyboardUsage.key(of: usage) else { return [] }
            return [.action(isDown ? .keyDown(key) : .keyUp(key), on: nil)]
        case .text(let text): return [.action(.type(text), on: nil)]
        case .scroll(let dx, let dy): return scroll(Int(dx), Int(dy), state)
        case .pointer(let display, let buttons, let x, let y):
            guard let shown = state.displays.first(where: { $0.index == Int(display) }) else { return [] }
            let place = DisplayPoint(
                x: ScreenWire.pixel(at: x, side: shown.width), y: ScreenWire.pixel(at: y, side: shown.height),
                display: shown.index)
            return point(at: place, buttons, state)
        case .pointerRelative(let buttons, let dx, let dy):
            if state.takesRelativePointer { return move(by: Int(dx), Int(dy), buttons, state) }
            guard let place = place(on: state) else { return [] }
            let shown = state.displays.first { $0.index == place.display }
            return point(
                at: DisplayPoint(
                    x: min(max(place.x + Int(dx), 0), (shown?.width ?? 1) - 1),
                    y: min(max(place.y + Int(dy), 0), (shown?.height ?? 1) - 1), display: place.display),
                buttons, state)
        }
    }

    // Where the pointer is, or the middle of the first display before any.
    private func place(on state: ScreenState) -> DisplayPoint? {
        if let point, state.displays.contains(where: { $0.index == point.display }) { return point }
        return state.displays.first.map { DisplayPoint(x: $0.width / 2, y: $0.height / 2, display: $0.index) }
    }

    private mutating func point(at place: DisplayPoint, _ buttons: PointerButtons, _ state: ScreenState) -> [ScreenStep]
    {
        (point, isOnMouse) = (place, false)
        let frame = state.displays.first { $0.index == place.display }?.frame
        var steps = letUp(allBut: buttons, at: place)
        for (button, bit) in Self.buttons where buttons.contains(bit) && down[button] == nil {
            down[button] = .tablet
            steps.append(.action(.buttonDown(button, at: place), on: frame))
        }
        // A press or a release of the tablet's carries the place.
        let isPlaced = steps.contains { if case .action = $0 { true } else { false } }
        return isPlaced ? steps : steps + [.action(.move(to: place), on: nil)]
    }

    // Motion first, with the buttons held until now. A release goes apart, as the machine takes one at any time.
    private mutating func move(by dx: Int, _ dy: Int, _ buttons: PointerButtons, _ state: ScreenState) -> [ScreenStep] {
        var steps: [ScreenStep] = []
        if dx != 0 || dy != 0 {
            isOnMouse = true
            steps.append(.mouse(MouseReport(deltaX: dx, deltaY: dy, buttons: onMouse)))
        }
        steps += letUp(allBut: buttons, at: place(on: state))
        let before = onMouse
        for (button, bit) in Self.buttons where buttons.contains(bit) && down[button] == nil { down[button] = .mouse }
        if onMouse != before { steps.append(.mouse(MouseReport(buttons: onMouse))) }
        return steps
    }

    private var onMouse: Set<MouseButton> { Set(down.filter { $0.value == .mouse }.keys) }

    private mutating func letUp(allBut buttons: PointerButtons, at place: DisplayPoint?) -> [ScreenStep] {
        var steps: [ScreenStep] = []
        let before = onMouse
        for (button, bit) in Self.buttons where !buttons.contains(bit) {
            guard down.removeValue(forKey: button) == .tablet, let place else { continue }
            steps.append(.action(.buttonUp(button, at: place), on: nil))
        }
        if onMouse != before { steps.append(.mouse(MouseReport(buttons: onMouse))) }
        return steps
    }

    private mutating func scroll(_ dx: Int, _ dy: Int, _ state: ScreenState) -> [ScreenStep] {
        let unit = max(1, Int((state.scrollStep * Double(Self.notch)).rounded()))
        let x = Self.whole(dx, &unscrolled.x, unit)
        let y = Self.whole(dy, &unscrolled.y, unit)
        guard x != 0 || y != 0 else { return [] }
        let (deltaX, deltaY) = (Double(x) / Double(Self.notch), Double(y) / Double(Self.notch))
        // The tablet's wheel would put the pointer back where the tablet last had it.
        if isOnMouse { return [.mouse(MouseReport(buttons: onMouse, wheelX: deltaX, wheelY: deltaY))] }
        guard let place = place(on: state) else { return [] }
        return [.action(.scroll(at: place, deltaX: deltaX, deltaY: deltaY, modifiers: []), on: nil)]
    }

    // A turn the other way starts anew.
    private static func whole(_ delta: Int, _ left: inout Int, _ unit: Int) -> Int {
        if delta.signum() * left.signum() < 0 { left = 0 }
        left += delta
        let whole = left / unit * unit
        left -= whole
        return whole
    }
}
