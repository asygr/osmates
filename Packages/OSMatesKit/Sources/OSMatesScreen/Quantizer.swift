import Foundation

// How coarse each frame is. VideoToolbox asks for one on every frame of a session that sets one on any, and its own
// rate control then rests. Six steps halve or double a frame.
struct Quantizer {
    static let range = 20...46
    // Text at this one can still be read.
    static let coarse = 42
    // For new pages one after the other, as in a fast scroll. At `coarse` each could hold a slow link so long that the
    // next has moved further than the encoder looks, and none after it would be small again.
    static let coarsest = 50
    static let sharp = 22
    // Bytes for one piece of dense text at `coarse`, measured.
    static let densest = 3.6
    // How long a new page may hold the link before its frame gets coarser.
    static let longestPage = 0.08
    // Bytes for one piece of text to get one step sharper at `coarse`, measured. Ten steps down it is twice that.
    static let densestStep = 0.73
    // How long a sharper frame of a picture that stays may hold the link. The next picture has to wait for it.
    static let longestStep = 0.1

    private(set) var value = coarse
    private var weight = densest
    private var stepWeight = densestStep
    // A new page, which says nothing of how heavy the next frame will be.
    private var isPage = false
    // A new page too heavy for the link even at `coarse`, and nothing sharper sent since.
    private var isHeavy = false
    // Pieces of the picture that were written since it was last sharp.
    private var unsharp = 0

    var isSharp: Bool { value <= Self.sharp }

    // Before a new picture is encoded.
    mutating func prepare(_ change: PictureChange.Pieces, capacity: Double) {
        unsharp = max(isSharp ? 0 : unsharp, change.changed)
        let atCoarse = Double(change.new) * weight * 8 / capacity
        let expected = atCoarse * exp2(Double(Self.coarse - value) / 6)
        let limit = isHeavy ? Self.coarsest : Self.coarse
        isHeavy = atCoarse > Self.longestPage
        isPage = isHeavy || expected > Self.longestPage
        guard expected > Self.longestPage else { return }
        value = max(value, min(limit, value + Int((6 * log2(expected / Self.longestPage)).rounded(.up))))
    }

    // What the frame weighed. `room` is what the link takes in a frame's time.
    mutating func encoded(bytes: Int, new: Int, room: Double) {
        if new > 1000 {
            let sample = Double(bytes) / Double(new) / exp2(Double(Self.coarse - value) / 6)
            weight += (min(sample, Self.densest * 2) - weight) / 2
        }
        guard !isPage else { return }
        let share = Double(bytes) / max(room, 1)
        let change =
            switch share {
            case ..<0.9: -1
            case ...1.25: 0
            default: min(6, Int((6 * log2(share) * 0.6).rounded(.up)))
            }
        value = min(max(value + change, Self.range.lowerBound), Self.range.upperBound)
    }

    // The picture stays, so the next frame of it is sharper, by as much as the link takes in `longestStep`.
    mutating func sharpen(capacity: Double) {
        weight = Self.densest
        isHeavy = false
        let step = Self.longestStep * capacity / 8 / max(1, stepBytes(at: value))
        value = max(Self.sharp, value - Int(min(max(step, 2), 7)))
    }

    // What `sharpen` made, from the value before.
    mutating func sharpened(from before: Int, bytes: Int) {
        let expected = stepBytes(at: before) * Double(before - value)
        guard expected > 0, unsharp > 1000 else { return }
        stepWeight = min(
            max(stepWeight * (1 + Double(bytes) / expected) / 2, Self.densestStep / 4), Self.densestStep * 4)
    }

    private func stepBytes(at value: Int) -> Double {
        Double(unsharp) * stepWeight * exp2(Double(Self.coarse - value) / 10)
    }

    // A frame too heavy for the link was thrown away.
    mutating func remake() { value = max(value, Self.coarse) }
}
