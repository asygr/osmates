// How old an input is when it arrives, without trusting how long the network took. The Mac sends marks, the viewer
// answers each at once with its own clock, and that answer can't have been made before the mark was sent. So the age
// here is less than the true one only by what the two clocks drift apart in the last minute: what holds the stream back
// makes input look older.
//
// Times are in ms. The Mac's are of a clock that doesn't go back, the viewer's of the clock its inputs carry.
public struct InputClock: Sendable {
    public static let oldestOnArrival: Int64 = 3_000
    public static let oldestWhenTaken: Int64 = 10_000
    // The last minute. No two clocks run equally fast, and an answer from hours ago would make input look too young.
    static let recentAnswers = 6

    private var lastMark: UInt32 = 0
    // When each mark was sent whose answer is still to come, the oldest first.
    private var waiting: [(number: UInt32, sent: Int64)] = []
    // Of the last marks answered: when each was sent, less the viewer's time in its answer. The largest is the closest.
    private var distances: [Int64] = []

    public init() {}

    // The number to send.
    public mutating func mark(at now: Int64) -> UInt32 {
        lastMark += 1
        waiting.append((lastMark, now))
        return lastMark
    }

    // False for any but the oldest mark without an answer, which closes the socket.
    public mutating func answered(_ number: UInt32, viewerTime: UInt32) -> Bool {
        guard let mark = waiting.first, mark.number == number else { return false }
        waiting.removeFirst()
        distances = distances.suffix(Self.recentAnswers - 1) + [mark.sent - Int64(viewerTime)]
        return true
    }

    // Nil before the first answer, when no input may come.
    public func age(ofInputAt viewerTime: UInt32, now: Int64) -> Int64? {
        distances.max().map { now - ($0 + Int64(viewerTime)) }
    }

    public func isTooLate(_ viewerTime: UInt32, now: Int64, limit: Int64 = oldestOnArrival) -> Bool {
        age(ofInputAt: viewerTime, now: now).map { $0 > limit } ?? true
    }
}
