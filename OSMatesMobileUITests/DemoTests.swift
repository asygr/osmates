import XCTest

// The way a person without a Mac takes, and App Review: from the first page through the demo.
final class DemoTests: XCTestCase {
    override func setUp() async throws { continueAfterFailure = false }

    @MainActor func testTheDemoOpensAMachineAndLeaves() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-scene", "empty"]
        app.launch()
        app.buttons["Try the Demo"].firstMatch.tap()
        let machine = app.staticTexts["ubuntu-dev"].firstMatch
        XCTAssertTrue(machine.waitForExistence(timeout: 20))
        machine.tap()
        XCTAssertTrue(app.staticTexts["Operating System, Ubuntu 26.04 LTS"].firstMatch.waitForExistence(timeout: 20))
        try useTheScreen(of: app)
        // An iPhone shows one column at a time.
        if !app.buttons["Leave Demo"].firstMatch.isHittable { app.buttons["BackButton"].firstMatch.tap() }
        app.buttons["Leave Demo"].firstMatch.tap()
        XCTAssertTrue(app.buttons["Try the Demo"].firstMatch.waitForExistence(timeout: 20))
    }

    // Watches the agent, takes control, opens the keyboard and gives control back.
    @MainActor private func useTheScreen(of app: XCUIApplication) throws {
        app.buttons["Open Screen"].firstMatch.tap()
        let screen = app.descendants(matching: .any)["Screen of “ubuntu-dev”"].firstMatch
        XCTAssertTrue(screen.waitForExistence(timeout: 20))
        XCTAssertFalse(app.buttons["Keyboard"].exists)
        let take = app.buttons["Take Control"].firstMatch
        XCTAssertTrue(take.waitForExistence(timeout: 20))
        take.tap()
        let keyboard = app.buttons["Keyboard"].firstMatch
        XCTAssertTrue(keyboard.waitForExistence(timeout: 20))
        XCTAssertEqual(screen.value as? String, "You’re in control")
        keyboard.tap()
        XCTAssertTrue(app.buttons["Escape"].firstMatch.waitForExistence(timeout: 20))
        app.buttons["Hide Keyboard"].firstMatch.tap()
        XCTAssertTrue(app.buttons["Escape"].firstMatch.waitForNonExistence(timeout: 20))
        app.buttons["Return Control"].firstMatch.tap()
        XCTAssertTrue(take.waitForExistence(timeout: 20))
        XCTAssertFalse(keyboard.exists)
        if app.buttons["Close"].firstMatch.exists {
            app.buttons["Close"].firstMatch.tap()
        } else {
            app.buttons["BackButton"].firstMatch.tap()
        }
        XCTAssertTrue(app.buttons["Open Screen"].firstMatch.waitForExistence(timeout: 20))
    }

    @MainActor func testEveryPageOfTheAppPassesTheAccessibilityAudit() throws {
        // One run names the faults of every page.
        continueAfterFailure = true
        let scenes = [
            "empty", "demo", "connecting", "stale", "machine", "machineSecure", "machineUnreachable", "machineGone",
            "screen", "screenControl", "screenTyping", "screenStalledTyping", "screenHidden", "screenLocked",
            "screenOff",
            "addMac",
            "address", "digitsFromAddress", "pairingOtherComputer", "settings", "macSettings", "license",
        ]
        for scene in scenes {
            try XCTContext.runActivity(named: scene) { _ in
                let app = XCUIApplication()
                app.launchArguments = ["-scene", scene]
                app.launch()
                XCTAssertTrue(app.wait(for: .runningForeground, timeout: 20))
                XCTAssertTrue(app.navigationBars.firstMatch.waitForExistence(timeout: 20))
                // The audits of contrast and text sizes also fail the system's own colors, toolbars and empty states.
                try app.performAccessibilityAudit(
                    for: [.elementDetection, .hitRegion, .sufficientElementDescription, .trait])
            }
        }
    }
}
