import AppKit
import Foundation
import OSMatesDomain
import XCTest

final class AgentQuestionUITests: UITestCase {
    private static let helperDomain = "com.osmates.OSMates.Remote"
    private var app: XCUIApplication!
    private var made: [String] = []
    private var paired: String?

    override func setUp() async throws {
        app = await UITestSupport.launch()
    }

    override func tearDown() async throws {
        _ = try? UITestSupport.osmates("agents", "revoke", UITestSupport.runner)
        // Both ends of the pairing with itself: the Mac it reaches, and the test identity it let in.
        if let paired {
            _ = try? UITestSupport.osmates("remote", "unpair", paired)
            _ = try? UITestSupport.osmates("remote", "unpair", "OSMates UI test")
            _ = try? UITestSupport.osmates("remote", "set", "network", "off")
        }
        for name in made.reversed() {
            UITestSupport.remove(name)
        }
        await app?.terminate()
    }

    @MainActor
    private func machine() throws -> String {
        let name = UITestSupport.uniqueName()
        made.append(name)
        try UITestSupport.createMachine(name)
        return name
    }

    // An agent allowed on `allowed` asks about `other`, and waits for the answer.
    @MainActor
    private func ask(on allowed: String, about other: String, mac: String? = nil) throws -> (MCPSession, Int) {
        let session = try UITestSupport.mcpSession(on: allowed, mac: mac)
        return (session, try session.start("vm_info", ["vm": other]))
    }

    // The app in front stays in front, and closing the panel answers nothing.
    @MainActor
    func testThePanelComesOverTheAppInFrontAndItsCloseAnswersNothing() throws {
        let name = try machine()
        let other = try machine()
        let finder = XCUIApplication(bundleIdentifier: "com.apple.finder")
        finder.activate()
        let (session, call) = try ask(on: name, about: other)
        defer { session.end() }
        let question = UITestSupport.questionPanel(of: app)
        XCTAssertTrue(question.waitForExistence(timeout: 20))
        XCTAssertEqual(NSWorkspace.shared.frontmostApplication?.bundleIdentifier, "com.apple.finder")
        XCTAssertTrue(UITestSupport.text(of: question.staticTexts["question.title"]).contains(other))
        try UITestSupport.audit(app)
        app.dialogs.firstMatch.buttons[XCUIIdentifierCloseWindow].click()
        XCTAssertTrue(question.waitForNonExistence(timeout: 5))
        XCTAssertFalse(try UITestSupport.openQuestions().isEmpty)

        // The click on the close button brought OSMates to the front.
        let library = UITestSupport.library(of: app)
        finder.activate()
        app.activate()
        XCTAssertTrue(question.waitForExistence(timeout: 10), "it comes back with OSMates")
        UITestSupport.answer("question.allow", in: question)
        XCTAssertFalse(try session.reply(to: call, of: "vm_info").isError)
        XCTAssertTrue(question.waitForNonExistence(timeout: 5))
        XCTAssertTrue(library.exists)
        // A day for the ad hoc signature of CI's tests, always for a team's.
        let runner = try XCTUnwrap(UITestSupport.runnerClient())
        XCTAssertEqual(try UITestSupport.runnerGrants(on: other).map(\.duration), [runner.kind.longest])
    }

    @MainActor
    func testReturnAllowsNothingAndEscapeIsDontAllow() throws {
        let name = try machine()
        let other = try machine()
        let window = UITestSupport.openAgents(app, section: "permissions")
        let (session, call) = try ask(on: name, about: other)
        defer { session.end() }
        let question = UITestSupport.questionPanel(of: app)
        XCTAssertTrue(question.waitForExistence(timeout: 20))
        let answer = window.buttons["agents.permissions.answer"].firstMatch
        XCTAssertTrue(answer.waitForExistence(timeout: 10))
        answer.click()
        XCTAssertTrue(UITestSupport.waitUntil(timeout: 10) { question.buttons["question.deny"].isEnabled })
        question.typeKey(.return, modifierFlags: [])
        XCTAssertTrue(question.exists, "Return allows nothing")
        question.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(try session.reply(to: call, of: "vm_info").isError)
        XCTAssertTrue(question.waitForNonExistence(timeout: 5))
    }

    @MainActor
    func testDeletingAsksWithKeepAndDelete() throws {
        let name = try machine()
        let session = try UITestSupport.mcpSession(on: name)
        defer { session.end() }
        let call = try session.start("vm_delete", ["vm": name])
        let question = UITestSupport.questionPanel(of: app)
        XCTAssertTrue(question.waitForExistence(timeout: 20))
        XCTAssertEqual(question.buttons["question.deny"].label, "Keep")
        XCTAssertEqual(question.buttons["question.allow"].label, "Delete")
        XCTAssertFalse(question.descendants(matching: .any)["question.duration"].exists)
        UITestSupport.answer("question.deny", in: question)
        XCTAssertTrue(try session.reply(to: call, of: "vm_delete").isError)
    }

    // The library stays usable while a question waits.
    @MainActor
    func testAQuestionWaitsWhileThePersonChecksActivityAndRemoves() throws {
        let name = try machine()
        let other = try machine()
        let (session, call) = try ask(on: name, about: other)
        defer { session.end() }
        let question = UITestSupport.questionPanel(of: app)
        XCTAssertTrue(question.waitForExistence(timeout: 20))
        try checkActivityAndRemove(name)
        XCTAssertTrue(question.exists)
        XCTAssertFalse(try UITestSupport.openQuestions().isEmpty)

        UITestSupport.answer("question.deny", in: question)
        XCTAssertTrue(try session.reply(to: call, of: "vm_info").isError)
        XCTAssertTrue(question.waitForNonExistence(timeout: 5))
    }

    @MainActor
    private func checkActivityAndRemove(_ name: String) throws {
        UITestSupport.sidebarRow("activity", in: app).click()
        XCTAssertTrue(UITestSupport.activityTable(of: app, timeout: 10).exists)
        UITestSupport.sidebarRow("permissions", in: app).click()
        let library = UITestSupport.library(of: app)
        let row = library.descendants(matching: .any).matching(
            NSPredicate(format: "identifier == %@ AND label CONTAINS %@", "agents.permissions.row", name)
        ).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        row.click()
        library.buttons["agents.permissions.remove"].click()
        XCTAssertTrue(
            UITestSupport.waitUntil(timeout: 10) { (try? UITestSupport.runnerGrants(on: name))?.isEmpty == true })
    }

    // A paired Mac's question, through this Mac paired with itself: it waits the same, names that Mac, and is answered
    // through it (ADR-0279).
    @MainActor
    func testAPairedMacsQuestionWaitsWhileThePersonChecksActivityAndRemoves() throws {
        let status = try UITestSupport.osmates("remote", "status")
        try XCTSkipIf(status.contains("This Network is on"), "This Network is on")
        let listed = try UITestSupport.osmates("remote", "devices", "--json")
        let devices = try JSONSerialization.jsonObject(with: Data(listed.utf8)) as? [String: Any]
        try XCTSkipIf(
            !((devices?["paired"] as? [Any] ?? []) + (devices?["reached"] as? [Any] ?? [])).isEmpty, "a Mac is paired")
        restoresDefault(Self.helperDomain, "OSMATES_REMOTE_TEST_OUTGOING_IDENTITY")
        restoresDefault(Self.helperDomain, "OSMATES_REMOTE_TEST_OUTGOING_NAME")
        for (key, value) in [
            ("OSMATES_REMOTE_TEST_OUTGOING_IDENTITY", "OSMates device (UI test)"),
            ("OSMATES_REMOTE_TEST_OUTGOING_NAME", "OSMates UI test"),
        ] {
            _ = try UITestSupport.run(
                URL(filePath: "/usr/bin/defaults"), ["write", Self.helperDomain, key, "-string", value])
        }
        _ = try UITestSupport.osmates("remote", "set", "network", "on")
        paired = "OSMates UI test"
        let mac = try UITestSupport.pairWithItself(app, in: self)
        paired = mac

        let name = try machine()
        let other = try machine()
        try UITestSupport.osmates(
            "agents", "allow", UITestSupport.runner, "--vm", name, "--for", "24h")
        let (session, call) = try ask(on: name, about: other, mac: mac)
        defer { session.end() }
        // This Mac is the host too: its own copy of the question comes first, then the paired Mac's.
        let question = UITestSupport.questionPanel(of: app)
        XCTAssertTrue(question.waitForExistence(timeout: 20))
        let answers = UITestSupport.openAgents(app, section: "permissions")
            .buttons.matching(identifier: "agents.permissions.answer")
        XCTAssertTrue(UITestSupport.waitUntil(timeout: 20) { answers.count == 2 })
        answers.element(boundBy: 1).click()
        let onMac = question.descendants(matching: .any)["question.mac"].firstMatch
        XCTAssertTrue(onMac.waitForExistence(timeout: 10))
        XCTAssertTrue(UITestSupport.text(of: onMac).contains(mac))

        try checkActivityAndRemove(name)
        XCTAssertTrue(question.exists, "the paired Mac's question still waits")

        UITestSupport.answer("question.deny", in: question)
        XCTAssertTrue(try session.reply(to: call, of: "vm_info").isError)
    }
}
