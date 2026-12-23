import CoreGraphics
import CoreText
import Foundation
import OSMatesApplication
import OSMatesDomain
import Synchronization

// The runner as a screen sees it: what it took, held on demand, each handed over inside the view's gate.
public final class FakeScreenMachine: ScreenMachine, Sendable {
    private struct State {
        var shown: ScreenState
        var taken: [ScreenStep] = []
        var isHeld = false
        var held: [CheckedContinuation<Void, Never>] = []
        var opened: [UUID] = []
        var ended: [RemoteViewEnd] = []
    }

    private let state: Mutex<State>

    public init(width: Int = 1920, height: Int = 1200) {
        state = Mutex(State(shown: Self.shown(width: width, height: height)))
    }

    public static func shown(
        width: Int, height: Int, takesInput: Bool = true, isResizing: Bool = false, epoch: UInt32 = 1
    ) -> ScreenState {
        ScreenState(
            displays: [
                ScreenState.Display(
                    index: 0, width: width, height: height,
                    frame: FrameID(epoch: DisplayEpoch(rawValue: epoch), number: 1), isResizing: isResizing)
            ], takesInput: takesInput, takesRelativePointer: true, scrollStep: 1.0 / 120, showsPointer: true)
    }

    public var shown: ScreenState {
        get { state.withLock { $0.shown } }
        set { state.withLock { $0.shown = newValue } }
    }

    public var taken: [ScreenStep] { state.withLock { $0.taken } }
    public var opened: [UUID] { state.withLock { $0.opened } }
    public var ended: [RemoteViewEnd] { state.withLock { $0.ended } }
    public var waiting: Int { state.withLock { $0.held.count } }

    public func hold() { state.withLock { $0.isHeld = true } }

    public func release() {
        let held = state.withLock { state in
            defer { (state.isHeld, state.held) = (false, []) }
            return state.held
        }
        for continuation in held { continuation.resume() }
    }

    public func screenState() async -> ScreenState { shown }

    public func take(_ step: ScreenStep, of view: UUID, before deadline: InputDeadline) async -> Bool {
        await withCheckedContinuation { continuation in
            let goesOn = state.withLock { state in
                if state.isHeld { state.held.append(continuation) }
                return !state.isHeld
            }
            if goesOn { continuation.resume() }
        }
        let admission = try? deadline.admit { state.withLock { $0.taken.append(step) } }
        return admission != .expired
    }

    public func screenOpened(_ view: UUID) async { state.withLock { $0.opened.append(view) } }

    public func screenEnded(_ view: UUID, _ end: RemoteViewEnd) async { state.withLock { $0.ended.append(end) } }
}

// A made desktop whose picture `number` is always the same pixels. Its top row of blocks holds the number and whether
// a button is down, so a decoded picture says which one it is.
public struct TestPicture: Sendable {
    public enum Content: String, CaseIterable, Sendable {
        // Text moving 8 pixels a picture, one more letter a picture, and another page each picture.
        case scroll, typing, pages
    }

    public static let block = 16
    private static let bits = 24
    private static let line = 18
    private static let cell = 8

    public let content: Content
    public let width: Int
    public let height: Int
    private let page: [UInt32]
    private let blank: [UInt32]
    private let pageHeight: Int

    public init(_ content: Content, width: Int, height: Int) {
        (self.content, self.width, self.height) = (content, width, height)
        pageHeight = content == .typing ? height : height * 2 + 512
        page = Self.text(width: width, height: pageHeight, hasText: true)
        blank = content == .typing ? Self.text(width: width, height: pageHeight, hasText: false) : []
    }

    public func draw(_ number: Int, isDown: Bool = false) -> CGImage? {
        var pixels = Data(count: width * height * 4)
        pixels.withUnsafeMutableBytes { bytes in
            let out = bytes.bindMemory(to: UInt32.self)
            let reach = pageHeight - height
            let offset =
                switch content {
                case .scroll: abs(number * 8 % (2 * reach) - reach)
                case .pages: number * 7001 % reach
                case .typing: 0
                }
            page.withUnsafeBufferPointer { page in
                _ = memcpy(out.baseAddress, page.baseAddress?.advanced(by: offset * width), width * height * 4)
            }
            if content == .typing { type(number, into: out) }
            mark(number, isDown, into: out)
        }
        guard let provider = CGDataProvider(data: pixels as CFData), let space = CGColorSpace(name: CGColorSpace.sRGB)
        else { return nil }
        return CGImage(
            width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4, space: space,
            bitmapInfo: CGBitmapInfo(
                rawValue: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.noneSkipFirst.rawValue),
            provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }

    private func type(_ number: Int, into out: UnsafeMutableBufferPointer<UInt32>) {
        let columns = (width / 2 - 40) / Self.cell
        for y in 4 * Self.line..<height {
            let typed = max(0, min(columns, number - (y / Self.line - 4) * columns)) * Self.cell + 40
            guard typed < width / 2 else { continue }
            blank.withUnsafeBufferPointer { blank in
                let (row, count) = (y * width + typed, (width / 2 - typed) * 4)
                _ = memcpy(out.baseAddress?.advanced(by: row), blank.baseAddress?.advanced(by: row), count)
            }
        }
    }

    private func mark(_ number: Int, _ isDown: Bool, into out: UnsafeMutableBufferPointer<UInt32>) {
        for bit in 0..<Self.bits + 3 {
            let isWhite =
                switch bit {
                case 0: true
                case Self.bits + 1: isDown
                case Self.bits + 2: false
                default: number >> (bit - 1) & 1 == 1
                }
            for y in 0..<Self.block {
                for x in 0..<Self.block { out[y * width + bit * Self.block + x] = isWhite ? .max : 0xFF00_0000 }
            }
        }
    }

    // From the brightness of a picture at a place, in the picture's own pixels.
    public static func read(_ brightness: (_ x: Int, _ y: Int) -> UInt8) -> (number: Int, isDown: Bool)? {
        func isWhite(_ bit: Int) -> Bool { brightness(bit * block + block / 2, block / 2) > 126 }
        guard isWhite(0), !isWhite(bits + 2) else { return nil }
        let number = (0..<bits).reduce(0) { isWhite($1 + 1) ? $0 | 1 << $1 : $0 }
        return (number, isWhite(bits + 1))
    }

    private static func text(width: Int, height: Int, hasText: Bool) -> [UInt32] {
        var pixels = [UInt32](repeating: 0, count: width * height)
        let words = [
            "let", "func", "guard", "return", "window.display", "at(index)", "0x3FA2", "await", "->", "== nil",
            "// waits for the queue", "{ state in", "}", "width * 2", "true", "CGFloat", "日本語", "async",
        ]
        let colors: [CGColor] = [
            (0.98, 0.4, 0.55), (0.4, 0.8, 1), (0.9, 0.9, 0.9), (0.6, 0.85, 0.5), (0.95, 0.75, 0.35),
            (0.7, 0, 0.35), (0.05, 0.25, 0.8), (0.1, 0.1, 0.1), (0.15, 0.45, 0.1), (0.75, 0.1, 0.1),
        ].map { CGColor(srgbRed: $0.0, green: $0.1, blue: $0.2, alpha: 1) }
        var random: UInt64 = 88_172_645_463_325_252
        func next(_ count: Int) -> Int {
            random ^= random << 13
            random ^= random >> 7
            random ^= random << 17
            return Int(random % UInt64(count))
        }
        let font = CTFontCreateWithName("Menlo" as CFString, 13, nil)
        pixels.withUnsafeMutableBytes { bytes in
            guard let space = CGColorSpace(name: CGColorSpace.sRGB),
                let context = CGContext(
                    data: bytes.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                    space: space,
                    bitmapInfo: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.noneSkipFirst.rawValue)
            else { return }
            for side in 0..<2 {
                context.setFillColor(CGColor(gray: side == 0 ? 0.12 : 1, alpha: 1))
                context.fill(CGRect(x: side * width / 2, y: 0, width: width / 2, height: height))
                guard hasText else { continue }
                for index in 0..<height / line {
                    let whole = NSMutableAttributedString(string: String(repeating: " ", count: next(4) * 4))
                    while whole.length < width / 2 / cell {
                        whole.append(
                            NSAttributedString(
                                string: words[next(words.count)] + " ",
                                attributes: [
                                    NSAttributedString.Key(kCTFontAttributeName as String): font,
                                    NSAttributedString.Key(kCTForegroundColorAttributeName as String):
                                        colors[side * 5 + next(5)],
                                ]))
                    }
                    context.saveGState()
                    context.clip(to: CGRect(x: side * width / 2, y: 0, width: width / 2 - 24, height: height))
                    context.textPosition = CGPoint(x: side * width / 2 + 40, y: height - index * line - 14)
                    CTLineDraw(CTLineCreateWithAttributedString(whole), context)
                    context.restoreGState()
                }
            }
        }
        return pixels
    }
}
