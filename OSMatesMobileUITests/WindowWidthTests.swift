import XCTest

final class WindowWidthTests: XCTestCase {
    override func setUp() async throws { continueAfterFailure = false }

    // An iPad's window starts wide, an iPhone's is always narrow.
    @MainActor func testAWindowKeepsItsPlaceWhenItsWidthChanges() throws {
        let isPad = UIDevice.current.userInterfaceIdiom == .pad
        let app = XCUIApplication()
        app.launchArguments = ["-scene", "demo"]
        app.launch()
        // An iPhone Duo's tabs stand at the side, in no tab bar element. A row of the sidebar is no button.
        let machinesTab = app.buttons["Machines"].firstMatch
        let settingsTab = app.buttons["Settings"].firstMatch
        let search = app.searchFields.firstMatch
        XCTAssertTrue(app.staticTexts["Windows 11"].firstMatch.waitForExistence(timeout: 20))
        if !search.isHittable { app.swipeDown() }
        XCTAssertTrue(search.waitForExistence(timeout: 20))
        XCTAssertNotEqual(settingsTab.exists, isPad)
        search.tap()
        // The keyboard would lie over the window's corner.
        search.typeText("Win\n")
        app.staticTexts["Windows 11"].firstMatch.tap()
        let machine = app.navigationBars["Windows 11"]
        XCTAssertTrue(machine.waitForExistence(timeout: 20))

        if isPad {
            resize(app, by: -430)
            XCTAssertTrue(settingsTab.waitForExistence(timeout: 20))
            XCTAssertTrue(machine.exists)
        }
        settingsTab.tap()
        app.buttons["About OSMates"].firstMatch.tap()
        let about = app.navigationBars["About OSMates"]
        XCTAssertTrue(about.waitForExistence(timeout: 20))
        machinesTab.tap()
        XCTAssertTrue(machine.waitForExistence(timeout: 20))
        guard isPad else { return }

        settingsTab.tap()
        resize(app, by: 430)
        XCTAssertTrue(machinesTab.waitForNonExistence(timeout: 20))
        XCTAssertTrue(about.exists)
        XCTAssertEqual(search.value as? String, "Win")
        app.staticTexts["Windows 11"].firstMatch.tap()
        XCTAssertTrue(machine.waitForExistence(timeout: 20))
        search.buttons["Clear text"].tap()
        app.staticTexts["Settings"].firstMatch.tap()
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 20))
    }

    // Drags the corner that iPadOS draws on every window.
    @MainActor private func resize(_ app: XCUIApplication, by width: CGFloat) {
        let corner = app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 1, dy: 1))
            .withOffset(CGVector(dx: -6, dy: -6))
        corner.press(forDuration: 0.3, thenDragTo: corner.withOffset(CGVector(dx: width, dy: 0)))
    }
}
