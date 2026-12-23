import CoreGraphics
import Foundation

// A picture that stands for a machine's screen, and where what is typed shows on it.
public struct ScreenLook: Sendable {
    // An image file as large as the machine's display.
    public var image: Data
    // In the display's pixels, from its top left corner: the first letter's box.
    public var typing: CGRect
    // The words a field shows while it is empty, by their width. 0 for a prompt, which has a cursor of its own.
    public var placeholder: CGFloat
    // Of the text and what is under it, as sRGB.
    public var ink: SIMD3<Double>
    public var paper: SIMD3<Double>

    public init(image: Data, typing: CGRect, placeholder: CGFloat = 0, ink: SIMD3<Double>, paper: SIMD3<Double>) {
        self.image = image
        self.typing = typing
        self.placeholder = placeholder
        self.ink = ink
        self.paper = paper
    }
}
