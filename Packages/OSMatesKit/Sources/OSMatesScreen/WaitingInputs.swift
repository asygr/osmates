import OSMatesDomain
import OSMatesScreenWire

struct WaitingInput: Hashable {
    // Counted from 1 by both ends.
    var number: UInt32
    // On the viewer's clock, in ms.
    var time: UInt32
    var bytes: Int
    var input: ScreenInput
    // Only moves the pointer: no button changes with it.
    var isMove: Bool
    // The display under the pointer, and its size as the viewer last saw it.
    var display: UInt8?
    var aimedAt: ViewPixels?
    // The machine took input when it came.
    var counts: Bool
}

// Input the machine hasn't taken yet, in order, one at a time.
struct WaitingInputs {
    private var waiting: [WaitingInput] = []
    private(set) var underWay: WaitingInput?
    private var bytes = 0

    var oldest: WaitingInput? { underWay ?? waiting.first }

    mutating func add(_ item: WaitingInput) throws(ScreenInputEnd) {
        if let last = waiting.last, let merged = Self.merged(last, item) {
            bytes += merged.bytes - last.bytes
            waiting[waiting.count - 1] = merged
            return
        }
        let count = waiting.count + (underWay == nil ? 0 : 1)
        guard count < ScreenWire.maximumWaitingInputs, bytes + item.bytes <= ScreenWire.maximumWaitingBytes else {
            throw .malformed
        }
        waiting.append(item)
        bytes += item.bytes
    }

    mutating func start() -> WaitingInput? {
        guard underWay == nil, !waiting.isEmpty else { return nil }
        underWay = waiting.removeFirst()
        return underWay
    }

    mutating func finish() {
        bytes -= underWay?.bytes ?? 0
        underWay = nil
    }

    // What waits is still counted as done in its turn, and its buttons followed.
    mutating func discount() {
        for index in waiting.indices { waiting[index].counts = false }
    }

    private static func merged(_ last: WaitingInput, _ next: WaitingInput) -> WaitingInput? {
        guard last.isMove, next.isMove, last.counts == next.counts, let input = next.input.merged(after: last.input)
        else { return nil }
        var made = next
        made.input = input
        // The older half of a sum decides how long the whole may wait.
        if case .pointerRelative = input { made.time = last.time }
        return made
    }
}
