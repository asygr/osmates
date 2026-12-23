import OSMatesDomain
import OSMatesScreenWire

// Why input ends the view.
enum ScreenInputEnd: Error, Hashable {
    case malformed
    case tooLate
}

struct InputDelivery: Hashable {
    var input: ScreenInput
    // In ms on this Mac's clock: the machine must not take it later.
    var deadline: Int64
}

// Everything between a viewer's input and the machine: how old it is, what waits, what still counts. Times are in ms on
// the clock that goes on while the Mac sleeps.
struct ScreenInputs {
    private var clock = InputClock()
    private var waiting = WaitingInputs()
    private var sizes = SeenSizes()
    private var held = HeldInput()
    private var received: UInt32 = 0
    private var buttons: PointerButtons = []
    private var pointedAt: UInt8?
    // The machine takes input. Then when that began, nil for from the start.
    private(set) var takesInput: Bool
    private var takesSince: Int64?
    // The viewer's last View names a display.
    private var isViewed = false

    init(displays: [ScreenDisplay], takesInput: Bool) {
        self.takesInput = takesInput
        sizes.change(displays)
        pointedAt = sizes.primary
    }

    // Everything up to here was taken or left out.
    var doneThrough: UInt32 { waiting.oldest.map { $0.number &- 1 } ?? received }

    var isEmpty: Bool { waiting.oldest == nil }

    // MARK: What the Mac tells

    mutating func mark(at now: Int64) -> UInt32 { clock.mark(at: now) }

    mutating func change(_ displays: [ScreenDisplay], changing: Set<UInt8> = []) {
        sizes.change(displays, changing: changing)
        pointedAt = pointedAt ?? sizes.primary
    }

    mutating func sentFrame(_ sequence: UInt32, of display: UInt8, size: ViewPixels) {
        sizes.sent(sequence, of: display, size: size)
    }

    // The inputs that let everything go, when the machine stops taking input.
    mutating func setTakesInput(_ takes: Bool, at now: Int64) -> [ScreenInput] {
        guard takes != takesInput else { return [] }
        takesInput = takes
        takesSince = now
        return takes ? [] : letGo()
    }

    // What still waits doesn't count any more, or a key would go down again after this.
    private mutating func letGo() -> [ScreenInput] {
        waiting.discount()
        return held.letGo()
    }

    // MARK: What the viewer sends

    // The inputs that let everything go, when the viewer shows no display any more.
    mutating func setViewed(_ isViewed: Bool) -> [ScreenInput] {
        self.isViewed = isViewed
        return isViewed ? [] : letGo()
    }

    mutating func markSeen(_ number: UInt32, viewerTime: UInt32) throws(ScreenInputEnd) {
        guard clock.answered(number, viewerTime: viewerTime) else { throw .malformed }
    }

    mutating func frameDone(_ sequence: UInt32, of display: UInt8, isShown: Bool) {
        sizes.answered(sequence, of: display, isShown: isShown)
    }

    mutating func receive(_ input: ScreenInput, time: UInt32, bytes: Int, at now: Int64) throws(ScreenInputEnd) {
        received &+= 1
        let age = try age(of: time, at: now)
        let isLate = age > InputClock.oldestOnArrival
        let isMove = input.buttons == buttons
        if case .pointer(let display, _, _, _) = input {
            if isLate, isMove { return }
            pointedAt = display
        }
        guard !isLate else { throw .tooLate }
        buttons = input.buttons ?? buttons
        // What was made before the machine took input was meant for the screen of that time.
        let counts = takesInput && isViewed && now - age >= takesSince ?? .min
        try waiting.add(
            WaitingInput(
                number: received, time: time, bytes: bytes, input: input, isMove: isMove, display: pointedAt,
                aimedAt: sizes.seen(pointedAt), counts: counts))
    }

    // MARK: The machine's side

    // The next input for the machine, once it has taken the one before.
    mutating func next(at now: Int64) throws(ScreenInputEnd) -> InputDelivery? {
        while let item = waiting.start() {
            let left = InputClock.oldestWhenTaken - (try age(of: item.time, at: now))
            guard left >= 0 else { throw .tooLate }
            if item.counts {
                let isAimed = sizes.isCurrent(item.aimedAt, of: item.display)
                if let input = held.pass(item.input, isAimed: isAimed, displays: sizes) {
                    return InputDelivery(input: input, deadline: now + left)
                }
            } else {
                held.follow(item.input)
            }
            waiting.finish()
        }
        return nil
    }

    mutating func taken() { waiting.finish() }

    // Called now and then, for a machine that takes nothing.
    func check(at now: Int64) throws(ScreenInputEnd) {
        guard let oldest = waiting.oldest else { return }
        guard try age(of: oldest.time, at: now) <= InputClock.oldestWhenTaken else { throw .tooLate }
    }

    private func age(of time: UInt32, at now: Int64) throws(ScreenInputEnd) -> Int64 {
        guard let age = clock.age(ofInputAt: time, now: now) else { throw .malformed }
        return age
    }
}
