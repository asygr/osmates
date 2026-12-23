import CoreGraphics

// Where a machine's picture stands in its view, in points. Offsets are a scroll view's.
public struct PictureLayout: Hashable, Sendable {
    public struct Edges: Hashable, Sendable {
        public var top: CGFloat
        public var left: CGFloat
        public var bottom: CGFloat
        public var right: CGFloat

        public init(top: CGFloat = 0, left: CGFloat = 0, bottom: CGFloat = 0, right: CGFloat = 0) {
            self.top = top
            self.left = left
            self.bottom = bottom
            self.right = right
        }
    }

    private struct Side {
        // At rest and at both ends, each as a scroll view's offset.
        var rest: CGFloat
        var first: CGFloat
        var last: CGFloat
        var canMove: Bool

        // `edges` is out of the picture's reach at rest, `bars` lie over it.
        init(length: CGFloat, view: CGFloat, edges: (CGFloat, CGFloat), bars: (CGFloat, CGFloat)) {
            let free = view - edges.0 - edges.1
            let slack = max(0, (free - length) / 2)
            canMove = length > free - bars.0 - bars.1
            first = -(edges.0 + (canMove ? max(slack, bars.0) : slack))
            last = length - view + edges.1 + (canMove ? max(slack, bars.1) : slack)
            rest = -(edges.0 + slack)
        }

        func offset(from current: CGFloat) -> CGFloat { canMove ? min(max(current, first), last) : rest }
    }

    // Closer to the edge than this, the pointer moves the picture.
    private static let margin: CGFloat = 44

    public let view: CGSize
    public let edges: Edges
    public let bars: Edges
    // In the machine's pixels.
    public let display: CGSize
    // At the smallest zoom.
    public let base: CGSize
    public let largestZoom: CGFloat

    // Nil while there is no room or nothing to show.
    public init?(view: CGSize, edges: Edges, bars: Edges = Edges(), display: CGSize, fillsWidth: Bool = false) {
        let free = CGSize(width: view.width - edges.left - edges.right, height: view.height - edges.top - edges.bottom)
        guard free.width > 0, free.height > 0, display.width > 0, display.height > 0 else { return nil }
        let width = free.width / display.width
        let scale = fillsWidth ? width : min(width, free.height / display.height)
        self.view = view
        self.edges = edges
        self.bars = bars
        self.display = display
        base = CGSize(width: display.width * scale, height: display.height * scale)
        // Two points for each of the machine's pixels is close enough for a finger.
        largestZoom = max(3, 2 / scale)
    }

    private func across(_ zoom: CGFloat) -> Side {
        Side(
            length: base.width * zoom, view: view.width, edges: (edges.left, edges.right),
            bars: (bars.left, bars.right))
    }

    private func down(_ zoom: CGFloat) -> Side {
        Side(
            length: base.height * zoom, view: view.height, edges: (edges.top, edges.bottom),
            bars: (bars.top, bars.bottom))
    }

    // MARK: - Moving the picture

    // What a scroll view adds around the picture, so that it can be pulled clear of what lies over it.
    public func inset(at zoom: CGFloat) -> Edges {
        let (across, down) = (across(zoom), down(zoom))
        return Edges(
            top: -down.first, left: -across.first, bottom: down.last - base.height * zoom + view.height,
            right: across.last - base.width * zoom + view.width)
    }

    public func rest(at zoom: CGFloat) -> CGPoint { CGPoint(x: across(zoom).rest, y: down(zoom).rest) }

    // The closest place to `offset` that shows no more than it has to beside the picture.
    public func offset(from offset: CGPoint, at zoom: CGFloat) -> CGPoint {
        CGPoint(x: across(zoom).offset(from: offset.x), y: down(zoom).offset(from: offset.y))
    }

    // While fingers zoom, the scroll view itself brings a picture back that went past its edge.
    public func offset(whileZoomingFrom offset: CGPoint, at zoom: CGFloat) -> CGPoint {
        let (across, down) = (across(zoom), down(zoom))
        return CGPoint(x: across.canMove ? offset.x : across.rest, y: down.canMove ? offset.y : down.rest)
    }

    public func canMove(at zoom: CGFloat) -> Bool { across(zoom).canMove || down(zoom).canMove }

    // Keeps the pointer where the person sees it.
    public func offset(following pointer: CGPoint, from offset: CGPoint, at zoom: CGFloat) -> CGPoint {
        func moved(_ side: Side, _ place: CGFloat, _ now: CGFloat, from start: CGFloat, to end: CGFloat) -> CGFloat {
            guard side.canMove else { return side.rest }
            let margin = min(Self.margin, (end - start) / 4)
            let shown = place - now
            let step = min(0, shown - start - margin) + max(0, shown - end + margin)
            return side.offset(from: now + step)
        }
        let place = CGPoint(
            x: pointer.x * scale(at: zoom), y: pointer.y * scale(at: zoom))
        return CGPoint(
            x: moved(
                across(zoom), place.x, offset.x, from: edges.left + bars.left, to: view.width - edges.right - bars.right
            ),
            y: moved(
                down(zoom), place.y, offset.y, from: edges.top + bars.top, to: view.height - edges.bottom - bars.bottom)
        )
    }

    // MARK: - Places

    // Points for one of the machine's pixels.
    public func scale(at zoom: CGFloat) -> CGFloat { zoom * base.width / display.width }

    // The machine's pixel under a finger.
    public func pixel(under finger: CGPoint, offset: CGPoint, at zoom: CGFloat) -> CGPoint {
        let scale = scale(at: zoom)
        return CGPoint(x: (finger.x + offset.x) / scale, y: (finger.y + offset.y) / scale)
    }

    // How far a finger's way moves the pointer: slow for a small target, fast across the screen.
    public func pointerStep(for way: CGPoint, speed: CGFloat, at zoom: CGFloat) -> CGVector {
        let gain = (0.8 + min(speed / 500, 2.2)) / scale(at: zoom)
        return CGVector(dx: way.x * gain, dy: way.y * gain)
    }
}

// Turns a finger's way into the wheel's units, three a point: a notch is 40 points.
public struct WheelSteps: Sendable {
    // Less than a unit, which waits for the next move.
    private var rest = CGPoint.zero

    public init() {}

    public mutating func add(_ way: CGPoint) -> (dx: Int, dy: Int) {
        let (x, y) = (rest.x - way.x * 3, rest.y - way.y * 3)
        rest = CGPoint(x: x - x.rounded(.towardZero), y: y - y.rounded(.towardZero))
        return (Int(x), Int(y))
    }

    public mutating func end() { rest = .zero }
}

// A second tap right after the first is a double click, which a system wants in one place.
public struct TapPlaces: Sendable {
    private var last: (place: CGPoint, time: Double)?

    public init() {}

    public mutating func place(of point: CGPoint, at time: Double) -> CGPoint {
        var place = point
        if let last, time - last.time < 0.4, hypot(last.place.x - point.x, last.place.y - point.y) < 30 {
            place = last.place
        }
        last = (place, time)
        return place
    }
}
