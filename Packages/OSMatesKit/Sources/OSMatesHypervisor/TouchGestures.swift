import Foundation
import OSMatesDomain

// A trackpad's gestures as two fingers on a touchscreen, in the display's pixels (ADR-0295): a scroll moves both, a
// pinch spreads them and a rotation turns them. Fingers that would leave the display lift and start over.
struct TouchGestures {
    enum Kind: Hashable {
        case scroll, pinch, rotation
    }

    enum Phase {
        case began, changed, ended
    }

    struct Motion {
        var x = 0.0
        var y = 0.0
        // How far apart the fingers come, as a factor.
        var spread = 1.0
        // Radians, clockwise as the display's y grows down.
        var turn = 0.0

        var isStill: Bool { x == 0 && y == 0 && spread == 1 && turn == 0 }
    }

    // The fingers' middle, their distance from it and the angle of the line through them.
    private struct Fingers {
        var x: Double
        var y: Double
        var radius: Double
        var angle: Double

        func moved(by motion: Motion) -> Fingers {
            Fingers(x: x + motion.x, y: y + motion.y, radius: radius * motion.spread, angle: angle + motion.turn)
        }

        func points(on display: Int) -> [DisplayPoint] {
            [1.0, -1.0].map { side in
                DisplayPoint(
                    x: Int((x + side * radius * cos(angle)).rounded()),
                    y: Int((y + side * radius * sin(angle)).rounded()), display: display)
            }
        }
    }

    // Shares of the display's shorter side.
    private static let scrollRadius = 0.05
    private static let pinchRadius = 0.15
    private static let leastRadius = 0.03

    private var active: Set<Kind> = []
    private var fingers: Fingers?

    var isTouching: Bool { fingers != nil }

    // The fingers' places after each step, in order: none lifts them.
    mutating func take(
        _ kind: Kind, _ phase: Phase, _ motion: Motion = Motion(), at point: DisplayPoint?, width: Int, height: Int
    ) -> [[DisplayPoint]] {
        if phase == .began { active.insert(kind) }
        guard active.contains(kind) else { return [] }
        var steps: [[DisplayPoint]] = []
        if !motion.isStill, let point, width > 0, height > 0 {
            steps = move(kind, by: motion, at: point, width: width, height: height)
        }
        if phase == .ended {
            active.remove(kind)
            if active.isEmpty { steps += end() }
        }
        return steps
    }

    mutating func end() -> [[DisplayPoint]] {
        active = []
        guard fingers != nil else { return [] }
        fingers = nil
        return [[]]
    }

    private mutating func move(_ kind: Kind, by motion: Motion, at point: DisplayPoint, width: Int, height: Int)
        -> [[DisplayPoint]]
    {
        let side = Double(min(width, height))
        func fits(_ fingers: Fingers) -> Bool {
            fingers.radius >= side * Self.leastRadius
                && fingers.points(on: point.display).allSatisfy {
                    (0..<width).contains($0.x) && (0..<height).contains($0.y)
                }
        }
        if let next = fingers?.moved(by: motion), fits(next) {
            fingers = next
            return [next.points(on: point.display)]
        }
        let radius = side * (kind == .scroll ? Self.scrollRadius : Self.pinchRadius)
        let centre = { (place: Int, size: Int) in
            max(radius, min(Double(place), Double(size - 1) - radius))
        }
        let start = Fingers(
            x: centre(point.x, width), y: centre(point.y, height), radius: radius,
            angle: kind == .scroll ? 0 : -.pi / 4)
        guard fits(start) else { return end() }
        let lifted: [[DisplayPoint]] = fingers == nil ? [] : [[]]
        let next = start.moved(by: motion)
        fingers = fits(next) ? next : start
        let places = [start, next].filter(fits).map { $0.points(on: point.display) }
        return lifted + places
    }
}
