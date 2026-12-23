import OSMatesDomain
import OSMatesScreenWire

// What size each display has, and what size the viewer last saw it with.
struct SeenSizes {
    private(set) var now: [UInt8: ViewPixels] = [:]
    private var changing: Set<UInt8> = []
    private var seen: [UInt8: ViewPixels] = [:]
    private var sent: [UInt8: [(sequence: UInt32, size: ViewPixels)]] = [:]
    private(set) var primary: UInt8?

    // `changing` have no size anyone could aim at now.
    mutating func change(_ displays: [ScreenDisplay], changing: Set<UInt8> = []) {
        self.changing = changing
        now = [:]
        for display in displays {
            now[display.id] = ViewPixels(width: Int(display.width), height: Int(display.height))
        }
        primary = displays.first(where: \.isPrimary)?.id ?? displays.first?.id
        // A display that comes counts as seen: no picture of another size was ever on the viewer's screen.
        seen = now.merging(seen.filter { now[$0.key] != nil }) { $1 }
        sent = sent.filter { now[$0.key] != nil }
    }

    mutating func sent(_ sequence: UInt32, of display: UInt8, size: ViewPixels) {
        guard now[display] != nil else { return }
        sent[display, default: []].append((sequence, size))
    }

    mutating func answered(_ sequence: UInt32, of display: UInt8, isShown: Bool) {
        guard let frame = sent[display]?.first(where: { $0.sequence == sequence }) else { return }
        sent[display]?.removeAll { $0.sequence <= sequence }
        if isShown { seen[display] = frame.size }
    }

    func seen(_ display: UInt8?) -> ViewPixels? { display.flatMap { seen[$0] } }

    func isCurrent(_ size: ViewPixels?, of display: UInt8?) -> Bool {
        guard let size, let display, !changing.contains(display) else { return false }
        return now[display] == size
    }
}
