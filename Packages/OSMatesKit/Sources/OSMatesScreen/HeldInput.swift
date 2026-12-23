import OSMatesScreenWire

// The keys and buttons that are down in the machine through this view. A button pressed while its press didn't count
// stays out of the machine until the viewer lets it go, or the next move would press it.
struct HeldInput {
    private var keys: Set<UInt16> = []
    private var viewer: PointerButtons = []
    private var leftOut: PointerButtons = []

    // What the machine gets for an input, nil for nothing.
    mutating func pass(_ input: ScreenInput, isAimed: Bool, displays: SeenSizes) -> ScreenInput? {
        switch input {
        case .key(let usage, true):
            guard ScreenWire.keyUsages.contains(usage) else { return nil }
            keys.insert(usage)
            return input
        case .key(let usage, false):
            return keys.remove(usage) == nil ? nil : input
        case .pointer(let display, let buttons, let x, let y):
            let down = pressed(buttons, isAimed: isAimed)
            // On a display that has gone, the buttons change where the pointer is.
            guard displays.now[display] != nil else { return .pointerRelative(buttons: down, dx: 0, dy: 0) }
            return .pointer(display: display, buttons: down, x: x, y: y)
        case .pointerRelative(let buttons, let dx, let dy):
            return .pointerRelative(buttons: pressed(buttons, isAimed: isAimed), dx: dx, dy: dy)
        case .scroll: return isAimed ? input : nil
        case .text: return input
        }
    }

    // While input doesn't count, the viewer's buttons are only followed.
    mutating func follow(_ input: ScreenInput) {
        guard let buttons = input.buttons else { return }
        _ = pressed(buttons, isAimed: false)
    }

    // The inputs that let everything go.
    mutating func letGo() -> [ScreenInput] {
        var made = keys.sorted().map { ScreenInput.key(usage: $0, isDown: false) }
        keys = []
        if !viewer.subtracting(leftOut).isEmpty { made.append(.pointerRelative(buttons: [], dx: 0, dy: 0)) }
        leftOut = viewer
        return made
    }

    private mutating func pressed(_ buttons: PointerButtons, isAimed: Bool) -> PointerButtons {
        leftOut.formIntersection(buttons)
        if !isAimed { leftOut.formUnion(buttons.subtracting(viewer)) }
        viewer = buttons
        return buttons.subtracting(leftOut)
    }
}
