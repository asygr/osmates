// How far a guest turned what it draws on its display, in degrees as Android counts them: at 90 the picture's top lies
// at the display's right edge (ADR-0296).
public enum ScreenTurn: Int, CaseIterable, Codable, Sendable {
    case none = 0
    case quarter = 90
    case half = 180
    case threeQuarters = 270

    public init?(quarters: Int) {
        guard (0..<4).contains(quarters) else { return nil }
        self = Self.allCases[quarters]
    }

    public var swapsSides: Bool { self == .quarter || self == .threeQuarters }

    // The picture's size upright on a display of `size`, and a display's under such a picture.
    public func turned(_ size: (width: Int, height: Int)) -> (width: Int, height: Int) {
        swapsSides ? (size.height, size.width) : size
    }

    // Where a point of the upright picture is on the display, whose size is `display`.
    public func place(x: Int, y: Int, on display: (width: Int, height: Int)) -> (x: Int, y: Int) {
        switch self {
        case .none: (x, y)
        case .quarter: (display.width - 1 - y, x)
        case .half: (display.width - 1 - x, display.height - 1 - y)
        case .threeQuarters: (y, display.height - 1 - x)
        }
    }
}
