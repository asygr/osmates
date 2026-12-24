import XCTest

// Starting, changing and deleting machines of the demo, as a person does it.
final class ManageTests: XCTestCase {
    override func setUp() async throws { continueAfterFailure = false }

    @MainActor private func launch(_ scene: String) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-scene", scene]
        app.launch()
        return app
    }

    // Kept with the results, to look at.
    @MainActor private func keep(_ name: String) {
        let picture = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        picture.name = name
        picture.lifetime = .keepAlways
        add(picture)
    }

    @MainActor func testAMachineStartsAndShutsDown() throws {
        let app = launch("machineOff")
        let start = app.buttons["Start"].firstMatch
        XCTAssertTrue(start.waitForExistence(timeout: 20))
        start.tap()
        let power = app.buttons["Power"].firstMatch
        XCTAssertTrue(app.staticTexts["Status, Running"].firstMatch.waitForExistence(timeout: 20))
        power.tap()
        XCTAssertTrue(app.buttons["Suspend"].firstMatch.waitForExistence(timeout: 20))
        keep("menu-power")
        app.buttons["Shut Down"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["Status, Off"].firstMatch.waitForExistence(timeout: 20))
    }

    @MainActor func testTheMoreMenuSaysWhyDeletingCannotBeDone() throws {
        let app = launch("machine")
        let more = app.buttons["More"].firstMatch
        XCTAssertTrue(more.waitForExistence(timeout: 20))
        more.tap()
        let delete = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Delete Machine'")).firstMatch
        XCTAssertTrue(delete.waitForExistence(timeout: 20))
        XCTAssertFalse(delete.isEnabled)
        keep("menu-more")
    }

    @MainActor func testANewMachineAppearsInTheList() throws {
        let app = launch("newMachine")
        let password = app.secureTextFields["Password"].firstMatch
        XCTAssertTrue(password.waitForExistence(timeout: 20))
        XCTAssertFalse(app.buttons["Create"].firstMatch.isEnabled)
        password.tap()
        password.typeText("staged")
        let again = app.secureTextFields["Repeat Password"].firstMatch
        again.tap()
        again.typeText("staged")
        app.buttons["Create"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["Ubuntu 26.04 LTS"].firstMatch.waitForExistence(timeout: 20))
    }

    @MainActor func testASnapshotIsTaken() throws {
        let app = launch("machine")
        let snapshots = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Snapshots'")).firstMatch
        XCTAssertTrue(snapshots.waitForExistence(timeout: 20))
        snapshots.tap()
        let take = app.buttons["Take Snapshot…"].firstMatch
        XCTAssertTrue(take.waitForExistence(timeout: 20))
        take.tap()
        let name = app.textFields["Name"].firstMatch
        XCTAssertTrue(name.waitForExistence(timeout: 20))
        name.tap()
        name.typeText("Before lunch")
        app.buttons["Take"].firstMatch.tap()
        let taken = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Before lunch'")).firstMatch
        XCTAssertTrue(taken.waitForExistence(timeout: 20))
    }

    @MainActor func testASettingIsKept() throws {
        let app = launch("machineSettings")
        let sound = app.switches["Sound"].firstMatch
        XCTAssertTrue(sound.waitForExistence(timeout: 20))
        XCTAssertEqual(sound.value as? String, "1")
        sound.switches.firstMatch.tap()
        let isOff = expectation(for: NSPredicate(format: "value == '0'"), evaluatedWith: sound)
        wait(for: [isOff], timeout: 20)
        XCTAssertFalse(app.alerts.firstMatch.exists)
    }

    @MainActor func testAPageOfAMacThatIsAwayOffersNothing() throws {
        let app = launch("snapshotStale")
        let keep = app.switches["Keep"].firstMatch
        XCTAssertTrue(keep.waitForExistence(timeout: 20))
        let isOff = expectation(for: NSPredicate(format: "enabled == false"), evaluatedWith: keep)
        wait(for: [isOff], timeout: 20)
        let rename = app.buttons["Rename…"].firstMatch
        // On a short screen the list has no row yet for what is below it.
        if !rename.exists { app.swipeUp() }
        XCTAssertTrue(rename.waitForExistence(timeout: 20))
        XCTAssertFalse(rename.isEnabled)
        let revert = app.buttons["Revert…"].firstMatch
        XCTAssertTrue(revert.exists)
        XCTAssertFalse(revert.isEnabled)
        XCTAssertFalse(app.alerts.firstMatch.exists)
    }
}
