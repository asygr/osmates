import CoreVideo
import Darwin
import zlib

// How much of a picture the encoder has to write, by its luma, which every source's picture has once it is at the
// encoder's size. A piece is one row by 64 pixels, and flat ones don't count. The bytes go through memcmp and zlib, so
// a Debug build is as quick at it.
struct PictureChange {
    struct Pieces: Hashable {
        // Other than in the last encoded picture.
        var changed = 0
        // Of those, the ones that didn't only move up or down.
        var new = 0
    }

    static let side = 64
    // Rows the hardware encoders look up and down for a moved block. At 96 they write it anew.
    static let reach = 80
    // More pieces of one strip than this may be a scroll.
    static let fewest = 32
    private static let flat: UInt32 = 0

    private var last: [UInt32] = []
    private var pieces: [UInt32] = []
    private var width = 0
    private var height = 0

    // Two pictures of one size in the encoder's format.
    static func isSame(_ one: CVPixelBuffer, _ other: CVPixelBuffer) -> Bool {
        for buffer in [one, other] { CVPixelBufferLockBaseAddress(buffer, .readOnly) }
        defer { for buffer in [one, other] { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) } }
        for plane in 0..<2 {
            guard let first = CVPixelBufferGetBaseAddressOfPlane(one, plane),
                let second = CVPixelBufferGetBaseAddressOfPlane(other, plane)
            else { return false }
            let bytes = CVPixelBufferGetWidthOfPlane(one, plane) * (plane + 1)
            let (row, otherRow) = (
                CVPixelBufferGetBytesPerRowOfPlane(one, plane), CVPixelBufferGetBytesPerRowOfPlane(other, plane)
            )
            for y in 0..<CVPixelBufferGetHeightOfPlane(one, plane)
            where memcmp(first + y * row, second + y * otherRow, bytes) != 0 {
                return false
            }
        }
        return true
    }

    mutating func pieces(in picture: CVPixelBuffer) -> Pieces {
        let (wide, high) = (CVPixelBufferGetWidth(picture), CVPixelBufferGetHeight(picture))
        guard wide >= Self.side else { return Pieces(changed: high, new: high) }
        let strips = (wide + Self.side - 1) / Self.side
        if wide != width || high != height {
            (width, height) = (wide, high)
            last = Array(repeating: 1, count: strips * high)
            pieces = last
        }
        swap(&last, &pieces)
        read(picture, strips)
        var made = Pieces()
        for strip in 0..<strips { count(strip, into: &made) }
        return made
    }

    private mutating func read(_ picture: CVPixelBuffer, _ strips: Int) {
        CVPixelBufferLockBaseAddress(picture, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(picture, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddressOfPlane(picture, 0) else { return }
        let row = CVPixelBufferGetBytesPerRowOfPlane(picture, 0)
        let (width, height, side) = (width, height, Self.side)
        pieces.withUnsafeMutableBufferPointer { pieces in
            guard let out = pieces.baseAddress else { return }
            var strip = 0
            while strip < strips {
                let start = base + min(strip * side, width - side)
                let column = out + strip * height
                var y = 0
                while y < height {
                    let piece = start + y * row
                    column[y] = memcmp(piece, piece + 1, side - 1) == 0 ? Self.flat : Self.digest(piece)
                    y += 1
                }
                strip += 1
            }
        }
    }

    private static func digest(_ piece: UnsafeMutableRawPointer) -> UInt32 {
        UInt32(truncatingIfNeeded: crc32(0, piece.assumingMemoryBound(to: Bytef.self), uInt(side))) | 1
    }

    private func count(_ strip: Int, into made: inout Pieces) {
        pieces.withUnsafeBufferPointer { pieces in
            last.withUnsafeBufferPointer { last in
                guard let new = pieces.baseAddress?.advanced(by: strip * height),
                    let old = last.baseAddress?.advanced(by: strip * height)
                else { return }
                guard memcmp(new, old, height * MemoryLayout<UInt32>.size) != 0 else { return }
                let changed = Self.count(new, old, height, shift: 0)
                let shift = changed > Self.fewest ? Self.shift(new, old, height) : 0
                let hasMoved = shift != 0 && abs(shift) <= Self.reach
                made.changed += changed
                made.new += hasMoved ? min(changed, Self.count(new, old, height, shift: shift)) : changed
            }
        }
    }

    // Of the changed pieces, those that aren't `shift` rows further up in the last picture either.
    private static func count(
        _ new: UnsafePointer<UInt32>, _ old: UnsafePointer<UInt32>, _ height: Int, shift: Int
    ) -> Int {
        var (count, y) = (0, 0)
        while y < height {
            let piece = new[y]
            if piece != flat, piece != old[y] {
                let from = y - shift
                if from < 0 || from >= height || old[from] != piece { count += 1 }
            }
            y += 1
        }
        return count
    }

    // How far most of a sample of changed pieces moved.
    private static func shift(_ new: UnsafePointer<UInt32>, _ old: UnsafePointer<UInt32>, _ height: Int) -> Int {
        var votes: [Int: Int] = [:]
        let step = max(1, height / 24)
        var start = step / 2
        while start < height {
            defer { start += step }
            var y = start
            let end = min(start + step, height)
            while y < end, new[y] == flat || new[y] == old[y] { y += 1 }
            guard y < end else { continue }
            let piece = new[y]
            var (found, times, from) = (0, 0, 0)
            while from < height {
                if old[from] == piece { (found, times) = (y - from, times + 1) }
                from += 1
            }
            if times == 1 { votes[found, default: 0] += 1 }
        }
        guard let best = votes.max(by: { $0.value < $1.value }), best.value > 2 else { return 0 }
        return best.key
    }
}
