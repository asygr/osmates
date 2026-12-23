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
        // An iPhone shows one column at a time.
        if !app.buttons["Leave Demo"].firstMatch.isHittable { app.buttons["BackButton"].firstMatch.tap() }
        app.buttons["Leave Demo"].firstMatch.tap()
        XCTAssertTrue(app.buttons["Try the Demo"].firstMatch.waitForExistence(timeout: 20))
    }

    @MainActor func testEveryPageOfTheAppPassesTheAccessibilityAudit() throws {
        // One run names the faults of every page.
        continueAfterFailure = true
        let scenes = [
            "empty", "demo", "connecting", "stale", "machine", "machineSecure", "machineUnreachable", "machineGone",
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
