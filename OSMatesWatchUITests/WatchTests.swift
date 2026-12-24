import XCTest

final class WatchTests: XCTestCase {
    override func setUp() async throws { continueAfterFailure = false }

    @MainActor private func open(_ scene: String) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-scene", scene]
        app.launch()
        return app
    }

    @MainActor private func scroll(_ app: XCUIApplication, to element: XCUIElement) {
        _ = element.waitForExistence(timeout: 20)
        for _ in 0..<12 where !(element.exists && element.isHittable) { app.swipeUp(velocity: .slow) }
        XCTAssertTrue(element.isHittable)
    }

    @MainActor func testTheDemoOpensAndLeaves() throws {
        let app = open("empty")
        let start = app.buttons["Try the Demo"]
        scroll(app, to: start)
        start.tap()
        XCTAssertTrue(app.staticTexts["Questions"].firstMatch.waitForExistence(timeout: 20))
        let leave = app.buttons["Leave Demo"]
        scroll(app, to: leave)
        leave.tap()
        XCTAssertTrue(start.waitForExistence(timeout: 20))
    }

    @MainActor func testAQuestionIsAllowedAfterAllOfItWasShown() throws {
        let app = open("questionQuick")
        let allow = app.buttons["Allow"]
        scroll(app, to: allow)
        XCTAssertTrue(app.buttons["Don’t Allow"].exists)
        allow.tap()
        XCTAssertTrue(allow.waitForNonExistence(timeout: 20))
    }

    // One that needs Face ID or a passcode can only be refused here.
    @MainActor func testAQuestionForTheIPhoneSaysSo() throws {
        for (scene, no) in [("questionNeedsPhone", "Keep"), ("questionOther", "Don’t Allow")] {
            let app = open(scene)
            scroll(app, to: app.staticTexts["To allow this, answer on your iPhone or Mac."])
            XCTAssertTrue(app.buttons[no].exists, scene)
            XCTAssertFalse(app.buttons["Allow"].exists || app.buttons["Delete"].exists, scene)
        }
    }

    @MainActor func testEveryPagePassesTheAccessibilityAudit() throws {
        continueAfterFailure = true
        for scene in [
            "empty", "list", "noMachines", "noQuestions", "connecting", "stale", "unreachable", "removed", "updateMac",
            "keysLocked", "questionQuick", "questionNeedsPhone", "questionFile", "questionNotFound", "questionNotSent",
            "questionAllowed", "questionWithdrawn",
        ] {
            try XCTContext.runActivity(named: scene) { _ in
                let app = open(scene)
                XCTAssertTrue(app.wait(for: .runningForeground, timeout: 20))
                try app.performAccessibilityAudit(for: [.hitRegion, .sufficientElementDescription, .trait])
            }
        }
    }
}
