import AppKit
import XCTest

// The contrast of a text as the screen shows it: a control app's audit on macOS 27.0.1 (26A434) fails black on white.
struct MeasuredContrast {
    // macOS draws its secondary text at 3.95:1 on white and 3.1:1 in an inspector.
    static let readable = 3.0
    // Less than this holds no text: it moved after the audit read the frame.
    static let blank = 1.2
    private struct Picture {
        let image: CGImage
        let frame: CGRect
    }

    private let pictures: [Picture]

    // The main screen, and the window by itself when it is on another one.
    @MainActor
    init?(window: XCUIElement? = nil) {
        guard let screen = NSScreen.screens.first?.frame else { return nil }
        var pictures = [Self.picture(XCUIScreen.main.screenshot(), of: CGRect(origin: .zero, size: screen.size))]
        if let window, window.exists, case let frame = window.frame,
            !CGRect(origin: .zero, size: screen.size).contains(frame)
        {
            pictures.append(Self.picture(window.screenshot(), of: frame))
        }
        self.pictures = pictures.compactMap(\.self)
        guard !self.pictures.isEmpty else { return nil }
    }

    @MainActor
    private static func picture(_ shot: XCUIScreenshot, of frame: CGRect) -> Picture? {
        shot.image.cgImage(forProposedRect: nil, context: nil, hints: nil).map { Picture(image: $0, frame: frame) }
    }

    // An issue without an element is of one that went meanwhile.
    func moved(_ issue: UITestSupport.AuditIssue) -> Bool {
        guard issue.type == .contrast else { return false }
        guard let frame = issue.element?.frame else { return true }
        return ratio(of: frame).map { $0 < Self.blank } ?? false
    }

    func picture(of frame: CGRect) -> CGImage? {
        crop(frame.insetBy(dx: -4, dy: -4))
    }

    func ratio(of frame: CGRect) -> Double? {
        guard let text = crop(frame) else { return nil }
        var bytes = [UInt8](repeating: 0, count: text.width * text.height * 4)
        let drawn = bytes.withUnsafeMutableBytes { buffer in
            guard let space = CGColorSpace(name: CGColorSpace.sRGB),
                let context = CGContext(
                    data: buffer.baseAddress, width: text.width, height: text.height, bitsPerComponent: 8,
                    bytesPerRow: text.width * 4, space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
            else { return false }
            context.draw(text, in: CGRect(x: 0, y: 0, width: text.width, height: text.height))
            return true
        }
        guard drawn else { return nil }
        return Self.ratio(
            ofLuminances: stride(from: 0, to: bytes.count, by: 4).map {
                0.2126 * Self.linear(bytes[$0]) + 0.7152 * Self.linear(bytes[$0 + 1])
                    + 0.0722 * Self.linear(bytes[$0 + 2])
            })
    }

    // The background is the median; the text is as far from it as the farthest fiftieth, so a stray pixel is not one,
    // or in a wide row, which text fills less of, as the hundredth pixel.
    static func ratio(ofLuminances luminances: [Double]) -> Double? {
        guard luminances.count >= 50 else { return nil }
        let sorted = luminances.sorted()
        let background = sorted[sorted.count / 2]
        let stray = min(sorted.count / 50, 100)
        let text = [sorted[stray], sorted[sorted.count - 1 - stray]]
        return text.map { (max($0, background) + 0.05) / (min($0, background) + 0.05) }.max()
    }

    private func crop(_ frame: CGRect) -> CGImage? {
        guard let picture = pictures.first(where: { $0.frame.contains(frame) }) else { return nil }
        // The picture's own size is in pixels.
        let scale = CGFloat(picture.image.width) / picture.frame.width
        return picture.image.cropping(
            to: CGRect(
                x: (frame.minX - picture.frame.minX) * scale, y: (frame.minY - picture.frame.minY) * scale,
                width: frame.width * scale, height: frame.height * scale))
    }

    private static func linear(_ byte: UInt8) -> Double {
        let value = Double(byte) / 255
        return value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
    }
}
