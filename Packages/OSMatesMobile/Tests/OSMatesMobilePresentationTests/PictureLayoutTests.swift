import CoreGraphics
import Testing

@testable import OSMatesMobilePresentation

@Suite struct PictureLayoutTests {
    let display = CGSize(width: 2560, height: 1600)
    // An iPhone upright and on its side.
    let upright = CGSize(width: 400, height: 860)
    let onItsSide = CGSize(width: 860, height: 400)

    @Test func thePictureStandsInTheMiddleOfWhatIsFree() throws {
        let edges = PictureLayout.Edges(top: 110, bottom: 90)
        let layout = try #require(PictureLayout(view: upright, edges: edges, display: display))
        #expect(layout.base == CGSize(width: 400, height: 250))
        #expect(layout.rest(at: 1) == CGPoint(x: 0, y: -315))
        #expect(!layout.canMove(at: 1))
        #expect(layout.offset(from: CGPoint(x: 50, y: 50), at: 1) == layout.rest(at: 1))
        #expect(layout.pixel(under: CGPoint(x: 200, y: 440), offset: layout.rest(at: 1), at: 1).x == 1280)
        #expect(layout.pixel(under: CGPoint(x: 200, y: 440), offset: layout.rest(at: 1), at: 1).y == 800)
        #expect(layout.pixel(under: CGPoint(x: 0, y: 315), offset: layout.rest(at: 1), at: 1) == .zero)
    }

    @Test func aZoomedPictureMovesToItsEdgesAndNoFurther() throws {
        let edges = PictureLayout.Edges(top: 110, bottom: 90)
        let layout = try #require(PictureLayout(view: upright, edges: edges, display: display))
        // 1600 by 1000 in a free part of 400 by 660.
        #expect(layout.canMove(at: 4))
        #expect(layout.offset(from: CGPoint(x: -500, y: -500), at: 4) == CGPoint(x: 0, y: -110))
        #expect(layout.offset(from: CGPoint(x: 5000, y: 5000), at: 4) == CGPoint(x: 1200, y: 230))
        #expect(layout.inset(at: 4) == edges)
        // The same finger covers a quarter of the pixels.
        let one = layout.pixel(under: CGPoint(x: 100, y: 0), offset: .zero, at: 1).x
        #expect(layout.pixel(under: CGPoint(x: 100, y: 0), offset: .zero, at: 4).x == one / 4)
        #expect(layout.largestZoom > 12)
    }

    @Test func barsLieOverThePictureUntilItIsPulledClear() throws {
        let bars = PictureLayout.Edges(top: 60, bottom: 72)
        let layout = try #require(PictureLayout(view: onItsSide, edges: .init(), bars: bars, display: display))
        #expect(layout.base == CGSize(width: 640, height: 400))
        // All of the height at rest.
        #expect(layout.rest(at: 1) == CGPoint(x: -110, y: 0))
        #expect(layout.offset(from: layout.rest(at: 1), at: 1) == layout.rest(at: 1))
        #expect(layout.canMove(at: 1))
        #expect(layout.offset(from: CGPoint(x: -110, y: -500), at: 1) == CGPoint(x: -110, y: -60))
        #expect(layout.offset(from: CGPoint(x: -110, y: 500), at: 1) == CGPoint(x: -110, y: 72))
        #expect(layout.inset(at: 1) == .init(top: 60, left: 110, bottom: 72, right: 110))
        #expect(layout.offset(from: CGPoint(x: 0, y: 5000), at: 2).y == 472)

        let bare = try #require(PictureLayout(view: onItsSide, edges: .init(), display: display))
        #expect(!bare.canMove(at: 1))
        #expect(bare.offset(from: CGPoint(x: -110, y: 72), at: 1) == bare.rest(at: 1))
    }

    @Test func aPictureThatFitsBetweenTheBarsStays() throws {
        let bars = PictureLayout.Edges(top: 60, bottom: 72)
        let wide = CGSize(width: 3840, height: 1080)
        let layout = try #require(PictureLayout(view: onItsSide, edges: .init(), bars: bars, display: wide))
        #expect(!layout.canMove(at: 1))
        #expect(layout.inset(at: 1).top == -layout.rest(at: 1).y)
    }

    @Test func thePictureFollowsThePointerOutFromUnderTheBars() throws {
        let bars = PictureLayout.Edges(top: 60, bottom: 72)
        let layout = try #require(PictureLayout(view: onItsSide, edges: .init(), bars: bars, display: display))
        let rest = layout.rest(at: 1)
        #expect(layout.offset(following: CGPoint(x: 1280, y: 800), from: rest, at: 1) == rest)
        #expect(layout.offset(following: CGPoint(x: 1280, y: 1599), from: rest, at: 1) == CGPoint(x: -110, y: 72))
        #expect(layout.offset(following: CGPoint(x: 1280, y: 0), from: rest, at: 1) == CGPoint(x: -110, y: -60))
        let zoomed = layout.offset(following: CGPoint(x: 2559, y: 800), from: .zero, at: 2)
        #expect(zoomed.x == 420.0)
    }

    @Test func theKeyboardLeavesThePictureItsWidth() throws {
        let keyboard = PictureLayout.Edges(bottom: 250)
        let layout = try #require(
            PictureLayout(view: onItsSide, edges: keyboard, display: display, fillsWidth: true))
        #expect(layout.base.width == 860 && layout.canMove(at: 1))
        let offset = layout.offset(following: CGPoint(x: 0, y: 1599), from: .zero, at: 1)
        #expect(offset == CGPoint(x: 0, y: layout.base.height - 150))
    }

    @Test func nothingHasALayoutWithoutRoom() {
        #expect(PictureLayout(view: .zero, edges: .init(), display: display) == nil)
        #expect(PictureLayout(view: upright, edges: .init(top: 900), display: display) == nil)
        #expect(PictureLayout(view: upright, edges: .init(), display: .zero) == nil)
    }

    @Test func aFasterFingerMovesThePointerFurther() throws {
        let layout = try #require(PictureLayout(view: upright, edges: .init(), display: display))
        let way = CGPoint(x: 10, y: -5)
        let (slow, fast) = (
            layout.pointerStep(for: way, speed: 0, at: 1), layout.pointerStep(for: way, speed: 5000, at: 1)
        )
        #expect(abs(slow.dx - 51.2) < 0.001 && abs(slow.dy + 25.6) < 0.001)
        #expect(abs(fast.dx - 192) < 0.001)
        #expect(abs(layout.pointerStep(for: way, speed: 0, at: 2).dx - 25.6) < 0.001)
    }

    @Test func aSlowScrollLosesNothing() {
        var wheel = WheelSteps()
        var sum = 0
        for _ in 0..<30 { sum += wheel.add(CGPoint(x: 0, y: -0.1)).dy }
        #expect((8...9).contains(sum))
        let step = wheel.add(CGPoint(x: 40, y: 0))
        #expect(step.dx == -120)
        wheel.end()
        let small = wheel.add(CGPoint(x: 0, y: -0.3))
        #expect(small.dy == 0)
    }

    @Test func aSecondTapCloseByIsInTheSamePlace() {
        var taps = TapPlaces()
        let (first, close, far) = (CGPoint(x: 100, y: 100), CGPoint(x: 110, y: 90), CGPoint(x: 200, y: 100))
        let places = [(first, 1), (close, 1.3), (far, 1.5), (first, 5), (close, 5.5)].map { taps.place(of: $0, at: $1) }
        #expect(places == [first, first, far, first, close])
    }
}
