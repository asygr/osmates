import XCTest

final class RecordingTests: XCTestCase {
    override func setUp() async throws { continueAfterFailure = false }

    @MainActor private func open(_ scene: String) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-scene", scene]
        app.launch()
        return app
    }

    @MainActor func testAStepMovesTheRecording() throws {
        let app = open("recordings")
        let row = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Claude Code'")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 30))
        row.tap()
        let next = app.buttons["Next Step"]
        XCTAssertTrue(next.waitForExistence(timeout: 20))
        wait(for: [expectation(for: NSPredicate(format: "isEnabled == true"), evaluatedWith: next)], timeout: 20)
        next.tap()
        next.tap()
        XCTAssertTrue(app.staticTexts["Video 1 of 2"].waitForExistence(timeout: 20))
        let back = app.buttons["Previous Step"]
        XCTAssertTrue(back.isEnabled)
        back.tap()
        for _ in 0..<4 { next.tap() }
        XCTAssertTrue(app.staticTexts["Video 2 of 2"].waitForExistence(timeout: 20))
        XCTAssertFalse(app.buttons["Share"].exists)
    }

    @MainActor func testTheNextVideoFollowsTheFirst() throws {
        let app = open("recording")
        let step = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Video 1, 0:10'")).firstMatch
        XCTAssertTrue(step.waitForExistence(timeout: 30))
        step.tap()
        XCTAssertTrue(app.staticTexts["Video 1 of 2"].waitForExistence(timeout: 20))
        // The player shows its controls after a tap.
        app.otherElements["Video"].firstMatch.tap()
        let play = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Play'")).firstMatch
        XCTAssertTrue(play.waitForExistence(timeout: 20))
        play.tap()
        XCTAssertTrue(app.staticTexts["Video 2 of 2"].waitForExistence(timeout: 40))
    }

    @MainActor func testTheListSaysThatRecordingIsOff() throws {
        let app = open("recordingsOff")
        XCTAssertTrue(app.staticTexts["Recording Is Off"].waitForExistence(timeout: 30))
    }

    @MainActor func testAMacIsTurnedOnForTheWatch() throws {
        let app = open("watchReady")
        let toggle = app.switches["Mac Studio"].firstMatch
        XCTAssertTrue(toggle.waitForExistence(timeout: 30))
        toggle.switches.firstMatch.tap()
        wait(for: [expectation(for: NSPredicate(format: "value == '1'"), evaluatedWith: toggle)], timeout: 20)
    }
}
