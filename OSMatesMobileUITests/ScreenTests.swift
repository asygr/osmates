import XCTest

// What fingers, keys and a pointer do on a machine's screen, by what the demo's Mac got of it.
final class ScreenTests: XCTestCase {
    private struct Place: Equatable {
        var x: Int
        var y: Int
    }

    override func setUp() async throws { continueAfterFailure = false }

    override func tearDown() async throws {
        await MainActor.run { XCUIDevice.shared.orientation = .portrait }
    }

    @MainActor func testDirectTouchClicksWhereItTouches() throws {
        let (app, screen) = try open(touch: "direct")
        let middle = screen.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        let beside = middle.withOffset(CGVector(dx: 60, dy: 0))
        let (first, second) = try twoTaps(on: screen, in: app)
        XCTAssertTrue(log(app).contains("release"))
        XCTAssertEqual(second.y, first.y, accuracy: 8)
        XCTAssertGreaterThan(second.x, first.x + 100)

        middle.press(forDuration: 0.8)
        XCTAssertEqual(try place("right", in: app).x, first.x, accuracy: 8)
        middle.press(forDuration: 0.8, thenDragTo: beside)
        let dropped = try place("drag", in: app)
        XCTAssertGreaterThan(dropped.x, first.x + 100)
        screen.swipeUp()
        XCTAssertGreaterThan(try values("scroll", in: app)[1], 0)
    }

    // An Android machine's own, whatever the setting says: a finger is down where it touches and moves with the hand.
    @MainActor func testAFingerIsTheTouchscreensOwn() throws {
        let (app, screen) = try open(touch: "trackpad", scene: "screenTouchscreen")
        let (first, second) = try twoTaps(on: screen, in: app)
        XCTAssertGreaterThan(second.x, first.x + 100)

        let middle = screen.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        middle.press(forDuration: 0.05, thenDragTo: middle.withOffset(CGVector(dx: 0, dy: -60)))
        XCTAssertLessThan(try place("drag", in: app).y, first.y - 100)
        try wait(for: "release", in: app)
        XCTAssertFalse(log(app).contains("scroll"))

        middle.press(forDuration: 1)
        XCTAssertEqual(try place("release", in: app, after: second).x, first.x, accuracy: 8)
        XCTAssertFalse(log(app).contains("right"), "the machine measures its own long press")

        app.toolbars.buttons["Back"].firstMatch.tap()
        try wait(for: "down 165, up 165", in: app)
        app.buttons["Home"].firstMatch.tap()
        try wait(for: "down 166, up 166", in: app)
        app.buttons["Recents"].firstMatch.tap()
        try wait(for: "down 167, up 167", in: app)
    }

    @MainActor func testAPinchMakesThePictureLarger() throws {
        let (app, screen) = try open(touch: "direct")
        if UIDevice.current.userInterfaceIdiom == .pad {
            // Beside the list a finger of the pinch would land on the list.
            app.buttons["More"].firstMatch.tap()
            app.buttons["Full Screen"].firstMatch.tap()
            XCTAssertTrue(app.buttons["Close"].firstMatch.waitForExistence(timeout: 20))
            XCTAssertTrue(app.buttons["Keyboard"].firstMatch.waitForExistence(timeout: 20))
        }
        let (first, second) = try twoTaps(on: screen, in: app)
        // On an iPad a pinch to twice the size starts with fingers too close to count as two.
        screen.pinch(withScale: 8, velocity: 8)
        let (third, fourth) = try twoTaps(on: screen, in: app, after: second)
        XCTAssertGreaterThan(fourth.x, third.x)
        // The same way covers fewer of the machine's pixels.
        XCTAssertLessThan(fourth.x - third.x, (second.x - first.x) * 3 / 4)
    }

    @MainActor func testATrackpadMovesThePointerAndClicksWhereItIs() throws {
        let (app, screen) = try open(touch: "trackpad")
        let corner = screen.coordinate(withNormalizedOffset: CGVector(dx: 0.6, dy: 0.55))
        corner.tap()
        XCTAssertEqual(try place("left", in: app), Place(x: 1280, y: 800))
        corner.press(forDuration: 0.05, thenDragTo: corner.withOffset(CGVector(dx: 80, dy: 0)))
        let moved = try place("move", in: app)
        XCTAssertGreaterThan(moved.x, 1280 + 80)
        corner.tap()
        XCTAssertEqual(try place("left", in: app, after: Place(x: 1280, y: 800)), moved)
        corner.press(forDuration: 0.8, thenDragTo: corner.withOffset(CGVector(dx: 0, dy: -60)))
        XCTAssertLessThan(try place("drag", in: app).y, moved.y)
    }

    @MainActor func testTypingReachesTheMachine() throws {
        let (app, _) = try open(touch: "direct")
        // An iPhone Duo's simulator passes a real keyboard's letters on with Command alone.
        app.typeKey("c", modifierFlags: .command)
        try wait(for: "down 227, down 6, up 6, up 227", in: app)
        app.buttons["Keyboard"].firstMatch.tap()
        XCTAssertTrue(app.buttons["Escape"].firstMatch.waitForExistence(timeout: 20))
        // A new simulator's keyboard shows a tip in place of its keys.
        let tip = app.buttons["Continue"].firstMatch
        if tip.waitForExistence(timeout: 3) { tip.tap() }
        // The field that takes the keyboard is hidden from accessibility, so typeText() finds no focus.
        for key in ["l", "s"] { app.keys[key].tap() }
        try wait(for: "text l, text s", in: app)
        app.keys["delete"].tap()
        try wait(for: "text s, down 42, up 42", in: app)
        app.buttons["Return"].firstMatch.tap()
        try wait(for: "down 40, up 40", in: app)
        app.buttons["Escape"].firstMatch.tap()
        try wait(for: "down 41, up 41", in: app)
    }

    @MainActor func testAPointerPressesItsOwnButtons() throws {
        guard XCUIDevice.shared.supportsPointerInteraction else { throw XCTSkip("Only an iPad has a pointer.") }
        let (app, screen) = try open(touch: "trackpad")
        let place = screen.coordinate(withNormalizedOffset: CGVector(dx: 0.7, dy: 0.5))
        place.click()
        let clicked = try self.place("left", in: app)
        XCTAssertNotEqual(clicked, Place(x: 1280, y: 800))
        place.rightClick()
        XCTAssertEqual(try self.place("right", in: app), clicked)
        place.click(forDuration: 0.3, thenDragTo: place.withOffset(CGVector(dx: 50, dy: 30)))
        XCTAssertGreaterThan(try self.place("drag", in: app).x, clicked.x + 100)
        place.scroll(byDeltaX: 0, deltaY: -100)
        XCTAssertNotEqual(try values("scroll", in: app)[1], 0)
    }

    @MainActor func testThePictureMovesOutFromUnderTheButtonsOnAPhonesSide() throws {
        let (app, screen) = try open(touch: "direct")
        guard app.frame.height > app.frame.width * 1.6 else {
            throw XCTSkip("An iPad's bars cover nothing, and an iPhone Duo's simulator doesn't turn.")
        }
        XCUIDevice.shared.orientation = .landscapeLeft
        XCTAssertTrue(app.wait(for: \.frame.isWide, toEqual: true, timeout: 20))
        let middle = screen.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        middle.tap()
        let first = try place("left", in: app)
        XCTAssertEqual(first.y, 800, accuracy: 40)
        middle.press(forDuration: 0.05, thenDragTo: middle.withOffset(CGVector(dx: 0, dy: -150)))
        middle.tap()
        XCTAssertGreaterThan(try place("left", in: app, after: first).y, first.y + 100)
        XCTAssertFalse(log(app).contains("scroll"))
    }

    @MainActor func testTheScreenComesBackAfterTheAppWasLeft() throws {
        let (app, screen) = try open(touch: "direct")
        // An iPhone Duo's simulator has no home button.
        XCUIApplication(bundleIdentifier: "com.apple.Preferences").activate()
        XCTAssertTrue(app.wait(for: .runningBackground, timeout: 20) || app.state == .runningBackgroundSuspended)
        app.activate()
        XCTAssertTrue(app.buttons["Keyboard"].firstMatch.waitForExistence(timeout: 20))
        screen.tap()
        _ = try place("left", in: app)
    }

    // MARK: -

    @MainActor private func open(touch: String, scene: String = "screenInput") throws -> (XCUIApplication, XCUIElement)
    {
        let app = XCUIApplication()
        app.launchArguments = ["-scene", scene, "-screenTouch", touch]
        app.launch()
        XCTAssertTrue(app.buttons["Keyboard"].firstMatch.waitForExistence(timeout: 30))
        return (app, app.descendants(matching: .any)["Screen of “ubuntu-dev”"].firstMatch)
    }

    @MainActor private func log(_ app: XCUIApplication) -> String {
        app.staticTexts["receivedInput"].firstMatch.label
    }

    @MainActor private func wait(for text: String, in app: XCUIApplication) throws {
        let log = app.staticTexts["receivedInput"].firstMatch
        let isThere = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "label CONTAINS %@", text), object: log)
        guard XCTWaiter().wait(for: [isThere], timeout: 20) == .completed else {
            return XCTFail("no “\(text)” in “\(log.label)”")
        }
    }

    // In the middle and 60 points beside it.
    @MainActor private func twoTaps(
        on screen: XCUIElement, in app: XCUIApplication, after old: Place? = nil
    ) throws -> (Place, Place) {
        let middle = screen.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        middle.tap()
        let first = try place("left", in: app, after: old)
        middle.withOffset(CGVector(dx: 60, dy: 0)).tap()
        return (first, try place("left", in: app, after: first))
    }

    // The numbers of the last line with this name.
    @MainActor private func values(_ name: String, in app: XCUIApplication) throws -> [Int] {
        try wait(for: "\(name) ", in: app)
        // The last moves of a gesture can still be on their way.
        var (last, now) = ("", log(app))
        while last != now {
            RunLoop.current.run(until: .now + 0.5)
            (last, now) = (now, log(app))
        }
        let line = try XCTUnwrap(now.components(separatedBy: ", ").last { $0.hasPrefix("\(name) ") })
        return line.split(separator: " ").dropFirst().compactMap { Int($0) }
    }

    @MainActor private func place(
        _ name: String, in app: XCUIApplication, after old: Place? = nil
    ) throws -> Place {
        for _ in 0..<20 {
            let values = try values(name, in: app)
            let place = Place(x: values[0], y: values[1])
            if place != old { return place }
        }
        XCTFail("nothing new after \(old.debugDescription)")
        return Place(x: 0, y: 0)
    }
}

extension CGRect {
    fileprivate var isWide: Bool { width > height }
}
