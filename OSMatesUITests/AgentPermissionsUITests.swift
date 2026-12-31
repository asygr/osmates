import Foundation
import OSMatesApplication
import OSMatesDomain
import XCTest

final class AgentPermissionsUITests: UITestCase {
    private var app: XCUIApplication!
    private var made: [String] = []

    override func setUp() async throws {
        app = await UITestSupport.launch()
    }

    override func tearDown() async throws {
        _ = try? UITestSupport.osmates("agents", "revoke", UITestSupport.runner)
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

    // The grant editor, not the Open panel's window or another sheet.
    @MainActor
    private func editor() -> XCUIElement {
        let sheet = app.descendants(matching: .any)["grant.sheet"].firstMatch
        XCTAssertTrue(sheet.waitForExistence(timeout: 10))
        return sheet
    }

    // The Agent pop-up lists known agents, so the runner must already have contacted OSMates.
    @MainActor
    func testAllowsAheadEditsAndRemoves() throws {
        let name = try machine()
        let other = try machine()
        try UITestSupport.osmates(
            "agents", "allow", UITestSupport.runner, "--vm", other, "--for", "24h")
        let runner = try XCTUnwrap(UITestSupport.runnerClient())
        let window = UITestSupport.openAgents(app, section: "permissions")
        window.buttons["agents.permissions.allow"].click()
        var sheet = editor()
        UITestSupport.choose(containing: runner.name, in: sheet.popUpButtons["grant.client"])
        UITestSupport.choose(containing: name, in: sheet.popUpButtons["grant.target"])
        try UITestSupport.audit(app)
        // Return must not grant access by accident.
        app.typeKey(.return, modifierFlags: [])
        XCTAssertTrue(sheet.exists)
        XCTAssertTrue(try UITestSupport.runnerGrants(on: name).isEmpty)
        sheet.buttons["grant.save"].click()
        XCTAssertTrue(
            UITestSupport.waitUntil(timeout: 10) { (try? UITestSupport.runnerGrants(on: name))?.isEmpty == false })
        XCTAssertEqual(try UITestSupport.runnerGrants(on: name).map(\.viewOnly), [false])
        XCTAssertEqual(try UITestSupport.runnerGrants(on: name).first?.duration, runner.kind.longest)

        let row = window.descendants(matching: .any).matching(
            NSPredicate(format: "identifier == %@ AND label CONTAINS %@", "agents.permissions.row", name)
        ).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        row.click()
        window.buttons["agents.permissions.edit"].click()
        sheet = editor()
        XCTAssertFalse(sheet.buttons["grant.save"].isEnabled, "nothing changed")
        UITestSupport.choose("View Only", in: sheet.popUpButtons["grant.access"])
        sheet.buttons["grant.save"].click()
        XCTAssertTrue(
            UITestSupport.waitUntil(timeout: 10) {
                (try? UITestSupport.runnerGrants(on: name))?.map(\.viewOnly) == [true]
            })
        XCTAssertEqual(try UITestSupport.runnerGrants(on: other).map(\.viewOnly), [false], "the other stays")

        row.click()
        window.buttons["agents.permissions.remove"].click()
        XCTAssertTrue(
            UITestSupport.waitUntil(timeout: 10) { (try? UITestSupport.runnerGrants(on: name))?.isEmpty == true })
        XCTAssertTrue(row.waitForNonExistence(timeout: 10))
    }

    // A grant made on the command line shows while Permissions is open, without a click.
    @MainActor
    func testAGrantFromTheCommandLineShowsWhilePermissionsIsOpen() throws {
        let name = try machine()
        let window = UITestSupport.openAgents(app, section: "permissions")
        try UITestSupport.osmates(
            "agents", "allow", UITestSupport.runner, "--vm", name, "--for", "24h")
        let row = window.descendants(matching: .any).matching(
            NSPredicate(format: "identifier == %@ AND label CONTAINS %@", "agents.permissions.row", name)
        ).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 15))
    }

    // A clone the agent made is its to use, made View Only and removed as any other machine.
    @MainActor
    func testAMachineTheAgentMadeIsListedAndRemoved() throws {
        let name = try machine()
        let clone = UITestSupport.uniqueName()
        made.append(clone)
        try UITestSupport.osmates("agents", "allow", UITestSupport.runner, "--new-machines", "--for", "24h")
        let session = try UITestSupport.mcpSession(on: name)
        defer { session.end() }
        try session.call("vm_clone", ["source": name, "name": clone])
        let window = UITestSupport.openAgents(app, section: "permissions")
        let row = window.descendants(matching: .any).matching(
            NSPredicate(format: "identifier == %@ AND label CONTAINS %@", "agents.permissions.row", clone)
        ).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        row.click()
        XCTAssertTrue(window.buttons["agents.permissions.edit"].isEnabled)
        try UITestSupport.audit(app)
        window.buttons["agents.permissions.remove"].click()
        XCTAssertTrue(row.waitForNonExistence(timeout: 10))

        // The runner's own row: the first one is an agent of the person's.
        window.descendants(matching: .any).matching(
            NSPredicate(format: "identifier == %@ AND label CONTAINS %@", "agents.permissions.row", name)
        ).firstMatch.rightClick()
        let runner = try XCTUnwrap(UITestSupport.runnerClient())
        let everything = app.menuItems["Remove Everything for “\(runner.name)”…"]
        XCTAssertTrue(everything.waitForExistence(timeout: 5))
        everything.click()
        let remove = app.sheets.buttons["Remove Everything"].firstMatch
        XCTAssertTrue(remove.waitForExistence(timeout: 5))
        remove.click()
        XCTAssertTrue(
            UITestSupport.waitUntil(timeout: 10) { (try? UITestSupport.runnerGrants(on: name))?.isEmpty == true })
    }

    // The toolbar's Machine picker keeps one machine's rows; another machine's row goes.
    @MainActor
    func testTheMachinePickerKeepsOneMachine() throws {
        let name = try machine()
        let other = try machine()
        for machine in [name, other] {
            try UITestSupport.osmates(
                "agents", "allow", UITestSupport.runner, "--vm", machine, "--for", "24h")
        }
        let window = UITestSupport.openAgents(app, section: "permissions")
        let rows = { (machine: String) in
            window.descendants(matching: .any).matching(
                NSPredicate(format: "identifier == %@ AND label CONTAINS %@", "agents.permissions.row", "“\(machine)”"))
        }
        XCTAssertTrue(rows(name).firstMatch.waitForExistence(timeout: 10))
        XCTAssertTrue(rows(other).firstMatch.waitForExistence(timeout: 10))
        UITestSupport.choose(containing: name, in: window.popUpButtons["library.machineFilter"])
        XCTAssertTrue(UITestSupport.waitUntil(timeout: 5) { rows(other).count == 0 }, "the other machine's row goes")
        XCTAssertTrue(rows(name).firstMatch.exists, "the chosen machine's row stays")
    }

    // Choose Program… allows a program that has not asked yet by the path of its executable, which osmatesd reads the
    // signature of; it then shows as an agent with its grant (ADR-0077 point 2).
    @MainActor
    func testChooseProgramAllowsAProgramThatHasNotAsked() throws {
        let name = try machine()
        let program = URL(filePath: "/usr/bin/true")
        let window = UITestSupport.openAgents(app, section: "permissions")
        window.buttons["agents.permissions.allow"].click()
        let sheet = editor()
        let client = sheet.popUpButtons["grant.client"]
        UITestSupport.choose("Choose Program…", in: client)
        try UITestSupport.choose(program, in: app)
        XCTAssertTrue(
            UITestSupport.waitUntil(timeout: 5) { UITestSupport.chosen(in: client).hasSuffix("/usr/bin/true") },
            UITestSupport.chosen(in: client))
        UITestSupport.choose(containing: name, in: sheet.popUpButtons["grant.target"])
        sheet.buttons["grant.save"].click()

        XCTAssertTrue(sheet.waitForNonExistence(timeout: 10), "Save closes the sheet")
        let permissions = try UITestSupport.agentPermissions()
        let allowed = try XCTUnwrap(permissions.clients.first { $0.client.executable == program.path })
        let machine = try XCTUnwrap(permissions.machineNames.first { $0.value == name }?.key)
        XCTAssertEqual(
            permissions.grants.filter { $0.clientKey == allowed.client.key && $0.target == .machine(machine) }
                .map(\.viewOnly),
            [false])
        try UITestSupport.osmates("agents", "revoke", program.path, "--vm", name)
    }
}

extension JSONDecoder {
    static var iso8601: JSONDecoder {
        PublishedJSON.decoder()
    }
}
