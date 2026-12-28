import Foundation

// The bytes of a stream from `start` on, which the requests of the agent port name by their offsets.
struct ByteWindow: Sendable {
    private(set) var start: UInt64 = 0
    private(set) var bytes = Data()

    var count: Int { bytes.count }
    var end: UInt64 { start + UInt64(bytes.count) }

    mutating func append(_ data: Data) {
        bytes.append(data)
    }

    // Lets go of what came before `offset`. False when that is not among the bytes.
    mutating func drop(before offset: UInt64) -> Bool {
        guard (start...end).contains(offset) else { return false }
        let count = Int(offset - start)
        if count > 0 {
            bytes = Data(bytes.dropFirst(count))
            start = offset
        }
        return true
    }

    mutating func takeFirst(_ count: Int) -> Data {
        let data = Data(bytes.prefix(count))
        _ = drop(before: start + UInt64(data.count))
        return data
    }

    // What fits in `room` of data that starts at `offset`, without what came before. False when it would leave a gap.
    mutating func accept(_ data: Data, at offset: UInt64, room: Int) -> Bool {
        guard offset <= end else { return false }
        let known = end - offset
        guard known < UInt64(data.count) else { return true }
        bytes.append(data.dropFirst(Int(known)).prefix(max(0, room - bytes.count)))
        return true
    }
}
