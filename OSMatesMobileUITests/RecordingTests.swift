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
        let back = app.buttons["Previous Step"]
        XCTAssertTrue(back.isEnabled)
        back.tap()
        XCTAssertFalse(app.buttons["Share"].exists)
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
