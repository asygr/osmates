import Accelerate
import CoreGraphics
import Foundation
import OSMatesDomain
import Synchronization

// Which way Android turned its screen. The image's CuttlefishService tells its host with a line on the kernel's console
// for each change, and the scanout keeps its size with the picture on its side (ADR-0296).
final class AndroidScreen: Sendable {
    private struct State {
        var turn = ScreenTurn.none
        var wanted: ScreenTurn?
        var changed: ContinuousClock.Instant?
        var isDue = false
        // The turns the guest told of, so that an older answer over adb doesn't undo a line.
        var told: UInt64 = 0
        // The console's line so far; nil once it is longer than any line about the screen.
        var line: [UInt8]? = []
    }

    static let longestLine = 160
    // A guest that turns on and on turns the window at most this often.
    static let leastInterval = Duration.milliseconds(500)

    private let state = Mutex(State())
    private let queue = DispatchQueue(label: "com.osmates.hypervisor.android-screen", qos: .userInteractive)
    private let interval: Duration
    // The scanout's own size.
    private let panel: @Sendable () -> (width: Int, height: Int)?
    // After `turn` changed, on the queue, with what it is by then.
    private let turned: @Sendable (ScreenTurn) -> Void

    init(
        interval: Duration = leastInterval, panel: @escaping @Sendable () -> (width: Int, height: Int)?,
        turned: @escaping @Sendable (ScreenTurn) -> Void
    ) {
        self.interval = interval
        self.panel = panel
        self.turned = turned
    }

    var turn: ScreenTurn { state.withLock { $0.turn } }
    var told: UInt64 { state.withLock { $0.told } }

    func read(_ bytes: UnsafeRawBufferPointer) {
        let lines = state.withLock { state -> [[UInt8]] in
            var lines: [[UInt8]] = []
            for byte in bytes {
                if byte == UInt8(ascii: "\n") {
                    if let line = state.line { lines.append(line) }
                    state.line = []
                } else if let count = state.line?.count {
                    if count < Self.longestLine { state.line?.append(byte) } else { state.line = nil }
                }
            }
            return lines
        }
        for line in lines {
            guard let panel = panel(), let turn = Self.turn(in: line, on: panel) else { continue }
            follow(turn)
        }
    }

    // `[   11.417690][ T1724] GceEventReporter: VIRTUAL_DEVICE_SCREEN_CHANGED width=2400 height=1080 dpi=420 rotation=90`,
    // and nothing for any other line. The size has to be the scanout's own as it is turned.
    static func turn(in line: [UInt8], on panel: (width: Int, height: Int)) -> ScreenTurn? {
        guard line.first == UInt8(ascii: "["), line.count <= longestLine, line.allSatisfy({ $0 < 0x80 }) else {
            return nil
        }
        var text = Substring(String(decoding: line, as: UTF8.self))
        if text.last == "\r" { text.removeLast() }
        let parts = text.split(separator: "] GceEventReporter: VIRTUAL_DEVICE_SCREEN_CHANGED ", maxSplits: 1)
        guard parts.count == 2, parts[0].allSatisfy({ "0123456789.[] TC".contains($0) }) else { return nil }
        var values: [Int] = []
        let words = parts[1].split(separator: " ", omittingEmptySubsequences: false)
        for (word, name) in zip(words, ["width=", "height=", "dpi=", "rotation="]) where word.hasPrefix(name) {
            let digits = word.dropFirst(name.count)
            guard (1...5).contains(digits.count), let value = Int(digits), String(value) == digits else { return nil }
            values.append(value)
        }
        guard words.count == 4, values.count == 4, let turn = ScreenTurn(rawValue: values[3]),
            turn.turned(panel) == (values[0], values[1])
        else { return nil }
        return turn
    }

    // What Android said over adb, unless it told of a turn since `told`.
    func take(_ turn: ScreenTurn, askedAt told: UInt64) {
        guard self.told == told else { return }
        follow(turn)
    }

    private func follow(_ turn: ScreenTurn) {
        let wait = state.withLock { state -> Duration? in
            state.told += 1
            state.wanted = turn
            guard !state.isDue else { return nil }
            state.isDue = true
            return state.changed.map { max(.zero, interval - (.now - $0)) } ?? .zero
        }
        guard let wait else { return }
        queue.asyncAfter(deadline: .now() + .nanoseconds(Int(wait / .nanoseconds(1)))) { [weak self] in self?.apply() }
    }

    private func apply() {
        let isNew = state.withLock { state in
            state.isDue = false
            guard let wanted = state.wanted.take(), wanted != state.turn else { return false }
            state.turn = wanted
            state.changed = .now
            return true
        }
        if isNew { turned(turn) }
    }

    func reset() {
        state.withLock { $0 = State(isDue: $0.isDue, told: $0.told + 1) }
        queue.async { [weak self] in self.map { $0.turned($0.turn) } }
    }

    // Of a machine that doesn't run yet: whoever restores it tells the others.
    func restore(_ turn: ScreenTurn) {
        state.withLock { $0.turn = turn }
    }

    // The picture upright, whose top lies `turn` clockwise from the scanout's.
    static func upright(_ image: CGImage, from turn: ScreenTurn) -> CGImage? {
        guard turn != .none else { return image }
        let (width, height) = turn.turned((image.width, image.height))
        guard image.bitsPerPixel == 32, let provider = image.dataProvider, let data = provider.data,
            let pixels = CFDataGetBytePtr(data), let space = image.colorSpace,
            CFDataGetLength(data) >= (image.height - 1) * image.bytesPerRow + image.width * 4
        else { return nil }
        var from = vImage_Buffer(
            data: UnsafeMutableRawPointer(mutating: pixels), height: vImagePixelCount(image.height),
            width: vImagePixelCount(image.width), rowBytes: image.bytesPerRow)
        var turned = Data(count: width * height * 4)
        let failure = turned.withUnsafeMutableBytes { bytes in
            var to = vImage_Buffer(
                data: bytes.baseAddress, height: vImagePixelCount(height), width: vImagePixelCount(width),
                rowBytes: width * 4)
            // Counterclockwise quarters, which the degrees count.
            return vImageRotate90_ARGB8888(
                &from, &to, UInt8(turn.rawValue / 90), [0, 0, 0, 0], vImage_Flags(kvImageNoFlags))
        }
        guard failure == kvImageNoError, let provider = CGDataProvider(data: turned as CFData) else { return nil }
        return CGImage(
            width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4, space: space,
            bitmapInfo: image.bitmapInfo, provider: provider, decode: nil, shouldInterpolate: false,
            intent: .defaultIntent)
    }
}

// Android's scanout with its picture upright.
final class TurnedDisplay: PresentedDisplay {
    private let panel: any PresentedDisplay
    private let screen: AndroidScreen

    init(_ panel: any PresentedDisplay, screen: AndroidScreen) {
        self.panel = panel
        self.screen = screen
    }

    func image() -> CGImage? { image(cursor: true) }

    func image(cursor: Bool) -> CGImage? {
        let turn = screen.turn
        return panel.image(cursor: cursor).flatMap { AndroidScreen.upright($0, from: turn) }
    }

    var size: (width: Int, height: Int)? { panel.size.map(screen.turn.turned) }
    var drawnSize: (width: Int, height: Int)? { panel.drawnSize.map(screen.turn.turned) }
    var isDrawn: Bool { panel.isDrawn }
    var frameCount: Int { panel.frameCount }
    var pictureCount: Int { panel.pictureCount }
    var turns: Bool { true }
}
