import XCTest

// Answering what an agent asks, as a person does it.
final class QuestionTests: XCTestCase {
    override func setUp() async throws { continueAfterFailure = false }

    @MainActor private func launch(_ scene: String) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-scene", scene]
        app.launch()
        return app
    }

    @MainActor private func text(_ start: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH %@", start)).firstMatch
    }

    @MainActor func testAQuestionOpensFromTheListAndIsAllowed() throws {
        let app = launch("questions")
        let row = text("Let “Codex” by OpenAI OpCo, LLC use “Windows 11”?", in: app)
        XCTAssertTrue(row.waitForExistence(timeout: 20))
        row.tap()
        let allow = app.buttons["Allow"].firstMatch
        XCTAssertTrue(allow.waitForExistence(timeout: 20))
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Allow For'")).firstMatch.tap()
        app.buttons["This Session"].firstMatch.tap()
        allow.tap()
        XCTAssertTrue(text("Allowed on this", in: app).waitForExistence(timeout: 20))
        XCTAssertTrue(allow.waitForNonExistence(timeout: 20))
    }

    @MainActor func testAQuestionIsRefused() throws {
        let app = launch("questionDeleteMachine")
        let deny = app.buttons["Keep"].firstMatch
        XCTAssertTrue(deny.waitForExistence(timeout: 20))
        deny.tap()
        XCTAssertTrue(text("Not allowed on this", in: app).waitForExistence(timeout: 20))
    }

    @MainActor func testAQuestionOfALaterMacHasNoAllow() throws {
        let app = launch("questionLaterKind")
        XCTAssertTrue(app.buttons["Don’t Allow"].firstMatch.waitForExistence(timeout: 20))
        XCTAssertFalse(app.buttons["Allow"].exists)
    }

    @MainActor func testAnAnswerElsewhereEndsTheQuestionHere() throws {
        let app = launch("questionAllowedElsewhere")
        XCTAssertTrue(text("Allowed on another device", in: app).waitForExistence(timeout: 20))
        XCTAssertTrue(text("Allowed For, Always", in: app).waitForExistence(timeout: 20))
        XCTAssertFalse(app.buttons["Allow"].exists)
    }

    // The machine's screen stays until the person asks for the question.
    @MainActor func testAQuestionOverAScreenOpensOnlyWithATap() throws {
        let app = launch("screenQuestion")
        let label = app.buttons["“Claude Code” asks for your permission"].firstMatch
        XCTAssertTrue(label.waitForExistence(timeout: 30))
        XCTAssertFalse(app.buttons["Don’t Allow"].exists)
        label.tap()
        XCTAssertTrue(app.buttons["Don’t Allow"].firstMatch.waitForExistence(timeout: 20))
        // The screen under it has a Close too, and an iPhone Duo keeps both outside the navigation bars.
        let close = app.buttons.matching(identifier: "Close")
        close.element(boundBy: close.count - 1).tap()
        XCTAssertTrue(app.buttons["Don’t Allow"].firstMatch.waitForNonExistence(timeout: 20))
    }

    @MainActor func testNotificationsTurnOnAndOff() throws {
        let app = launch("notificationsOff")
        let toggle = app.switches["When an Agent Asks"].firstMatch
        XCTAssertTrue(toggle.waitForExistence(timeout: 20))
        XCTAssertEqual(toggle.value as? String, "0")
        // A form's switch is the whole row, and only its end takes the tap.
        toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
        let isOn = NSPredicate(format: "value == '1'")
        wait(for: [XCTNSPredicateExpectation(predicate: isOn, object: toggle)], timeout: 20)
        toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
        let isOff = NSPredicate(format: "value == '0'")
        wait(for: [XCTNSPredicateExpectation(predicate: isOff, object: toggle)], timeout: 20)
    }
}
