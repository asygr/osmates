import CoreGraphics
import OSMatesScreenWire

// Where the machine's pointer is, in its display's pixels, and what to draw there.
public struct ScreenPointer: Hashable, Sendable {
    public enum Look: Hashable, Sendable {
        // The Mac doesn't have the machine's pointer, so the viewer draws one of its own where it points.
        case own
        case image(PointerImage)
        case hidden
        // The Mac drew it into the picture.
        case inPicture
    }

    public var place: CGPoint
    public var look = Look.own

    public init(place: CGPoint = .zero, look: Look = .own) {
        self.place = place
        self.look = look
    }

    static func clamped(_ place: CGPoint, to display: ScreenDisplay) -> CGPoint {
        CGPoint(
            x: min(max(place.x, 0), CGFloat(display.width) - 1), y: min(max(place.y, 0), CGFloat(display.height) - 1))
    }
}
