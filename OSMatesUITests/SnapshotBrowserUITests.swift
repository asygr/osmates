import OSMatesDomain
import XCTest

// A machine's Snapshots view in the library against the build's daemon (ADR-0079, ADR-0155 point 10).
final class SnapshotBrowserUITests: UITestCase {
    private var app: XCUIApplication!
    private var made: [String] = []

    override func setUp() async throws {
        app = await SnapshotsUITestSupport.launch()
    }

    override func tearDown() async throws {
        for name in made {
            UITestSupport.remove(name)
        }
        await app?.terminate()
    }

    // A running machine with "clean", "warm" and "paused", in its Snapshots view.
    @MainActor
    private func snapshotsView() throws -> (name: String, list: XCUIElement) {
        let name = UITestSupport.uniqueName()
        made.append(name)
        try SnapshotsUITestSupport.machineWithSnapshots(name)
        return (name, SnapshotsUITestSupport.list(of: name, in: app))
    }

    @MainActor
    private func row(_ snapshot: String, in list: XCUIElement) -> XCUIElement {
        let row = SnapshotsUITestSupport.row(snapshot, in: list)
        XCTAssertTrue(row.waitForExistence(timeout: 10), snapshot)
        return row
    }

    @MainActor
    private func words(_ snapshot: String, in list: XCUIElement) -> XCUIElement {
        let words = SnapshotsUITestSupport.words(snapshot, in: list)
        XCTAssertTrue(words.waitForExistence(timeout: 10), snapshot)
        return words
    }

    @MainActor
    func testShowsEachSnapshotInItsRow() throws {
        let (_, list) = try snapshotsView()
        XCTAssertEqual(list.label, "Snapshots")
        XCTAssertEqual(list.outlineRows.count, 3)
        let warm = words("warm", in: list).label
        XCTAssertFalse(warm.contains("with memory") || warm.contains("power cut"), warm)
        XCTAssertTrue(words("paused", in: list).label.contains("as after a power cut"))
        XCTAssertEqual(words("clean", in: list).label.components(separatedBy: ", ").count, 3, "name, date and size")
    }

    // A paused machine's disk is as after a power cut.
    @MainActor
    func testACrashConsistentSnapshotSaysSoInItsRowAndTheInspector() throws {
        let (_, list) = try snapshotsView()
        let words = words("paused", in: list)
        XCTAssertTrue(words.label.contains("as after a power cut"), words.label)
        XCTAssertTrue((words.value as? String)?.contains("as after a power cut") == true, "\(words.value ?? "")")

        words.click()

        let caveat = app.descendants(matching: .any)["snapshots.caveat"]
        XCTAssertTrue(caveat.waitForExistence(timeout: 10))
        XCTAssertTrue(UITestSupport.text(of: caveat).contains("did not write the machine’s cached data"))
        XCTAssertTrue(app.images["Screen of “paused”"].waitForExistence(timeout: 10))
    }

    @MainActor
    func testTakesTheFirstSnapshotFromTheEmptyView() throws {
        let name = UITestSupport.uniqueName()
        made.append(name)
        try UITestSupport.createMachine(name)
        let list = SnapshotsUITestSupport.list(of: name, in: app)
        XCTAssertTrue(app.staticTexts["No Snapshots"].waitForExistence(timeout: 10))

        app.buttons["snapshots.emptyTake"].click()
        let sheet = app.sheets.firstMatch
        XCTAssertTrue(sheet.waitForExistence(timeout: 5))
        let field = sheet.textFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.click()
        field.typeText("from the sheet")
        sheet.buttons["takeSnapshot.take"].click()

        XCTAssertTrue(SnapshotsUITestSupport.row("from the sheet", in: list).waitForExistence(timeout: 60))
        XCTAssertEqual(SnapshotsUITestSupport.names(of: name), ["from the sheet"])
    }

    @MainActor
    func testRevertAsksFirstAndCancelChangesNothing() throws {
        let (name, list) = try snapshotsView()
        words("clean", in: list).click()
        app.buttons["snapshots.revert"].click()

        let alert = app.sheets.firstMatch
        XCTAssertTrue(alert.waitForExistence(timeout: 5))
        XCTAssertTrue(alert.staticTexts["Revert “\(name)” to “clean”?"].exists)
        XCTAssertTrue(
            alert.staticTexts.containing(UITestSupport.texts("CONTAINS", "saves the disk first")).firstMatch.exists)
        alert.buttons["Cancel"].click()

        XCTAssertEqual(UITestSupport.status(of: name)?.state, .running)
        XCTAssertEqual(SnapshotsUITestSupport.names(of: name).count, 3)
    }

    // With the list focused, Delete deletes the selected snapshot and ⌘⌫ deletes no machine: one key, one meaning.
    @MainActor
    func testTheDeleteKeyDeletesTheSnapshotWhileCommandDeleteIsOff() throws {
        let (name, list) = try snapshotsView()
        words("clean", in: list).click()
        let menu = SnapshotsUITestSupport.machineMenu(of: app)
        XCTAssertFalse(menu.menuItems["Delete Machine…"].isEnabled)
        app.typeKey(.escape, modifierFlags: [])

        app.typeKey(.delete, modifierFlags: .command)
        XCTAssertFalse(app.sheets.firstMatch.waitForExistence(timeout: 3), "⌘⌫ asks nothing in the list")
        // To the app, where the row's click put the focus; an element's typeKey may move it.
        app.typeKey(.delete, modifierFlags: [])

        let alert = app.sheets.firstMatch
        XCTAssertTrue(alert.waitForExistence(timeout: 5))
        XCTAssertTrue(alert.staticTexts["Delete “clean”?"].exists)
        alert.buttons["Delete"].click()

        XCTAssertTrue(
            UITestSupport.waitUntil(timeout: 10) { SnapshotsUITestSupport.names(of: name) == ["warm", "paused"] })
        XCTAssertTrue(SnapshotsUITestSupport.row("clean", in: list).waitForNonExistence(timeout: 10))
        XCTAssertNotNil(UITestSupport.status(of: name))
    }

    // Quick Look shows the screen from a copy named after the snapshot, which goes once the preview closes.
    @MainActor
    func testSpaceShowsQuickLookAndItsCopyGoesWhenItCloses() throws {
        let (_, list) = try snapshotsView()
        words("warm", in: list).click()
        app.typeKey(" ", modifierFlags: [])

        XCTAssertTrue(SnapshotsUITestSupport.quickLook(of: "warm", in: app).waitForExistence(timeout: 10))
        XCTAssertFalse(SnapshotsUITestSupport.quickLookCopies.isEmpty)
        app.typeKey(" ", modifierFlags: [])

        XCTAssertTrue(SnapshotsUITestSupport.quickLook(of: "warm", in: app).waitForNonExistence(timeout: 10))
        XCTAssertTrue(UITestSupport.waitUntil(timeout: 10) { SnapshotsUITestSupport.quickLookCopies.isEmpty })
    }

    // The menu acts on the row it was opened on, not the selection.
    @MainActor
    func testTheContextMenuActsOnTheClickedRow() throws {
        let (_, list) = try snapshotsView()
        words("warm", in: list).click()
        words("clean", in: list).rightClick()
        app.windows.menuItems["Rename…"].click()

        let sheet = app.sheets.firstMatch
        XCTAssertTrue(sheet.waitForExistence(timeout: 5))
        XCTAssertTrue(sheet.staticTexts["Rename “clean”"].exists)
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(sheet.waitForNonExistence(timeout: 5))

        words("warm", in: list).rightClick()
        app.menuItems["Quick Look"].click()
        XCTAssertTrue(SnapshotsUITestSupport.quickLook(of: "warm", in: app).waitForExistence(timeout: 10))
        app.typeKey(" ", modifierFlags: [])
    }

    @MainActor
    func testReturnRenamesInASheetThatRefusesANameInUse() throws {
        let (name, list) = try snapshotsView()
        words("clean", in: list).click()
        app.typeKey(.return, modifierFlags: [])
        let field = app.sheets.textFields["renameSnapshot.name"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))

        field.typeKey("a", modifierFlags: .command)
        field.typeText("warm")
        XCTAssertTrue(app.sheets.descendants(matching: .any)["renameSnapshot.problem"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.sheets.buttons["renameSnapshot.rename"].isEnabled)

        field.typeKey("a", modifierFlags: .command)
        field.typeText("fresh\r")

        XCTAssertTrue(
            UITestSupport.waitUntil(timeout: 10) { SnapshotsUITestSupport.names(of: name).contains("fresh") })
        XCTAssertTrue(SnapshotsUITestSupport.row("fresh", in: list).waitForExistence(timeout: 10))
    }

    @MainActor
    func testKeepInTheRowsMenuKeepsTheSnapshot() throws {
        let (name, list) = try snapshotsView()
        words("clean", in: list).rightClick()
        let keep = app.menuItems["Keep"]
        XCTAssertTrue(keep.waitForExistence(timeout: 5))

        keep.click()

        XCTAssertTrue(
            UITestSupport.waitUntil(timeout: 10) {
                (try? SnapshotsUITestSupport.snapshots(of: name))?.first { $0.record.name == "clean" }?.record.isKept
                    == true
            })
        XCTAssertTrue(UITestSupport.waitUntil(timeout: 10) { self.words("clean", in: list).label.contains("Kept") })
    }

    @MainActor
    func testAutomaticSnapshotsOpensTheMachinesSettings() throws {
        _ = try snapshotsView()
        app.buttons["snapshots.automatic"].click()

        XCTAssertTrue(UITestSupport.machineSettingsWindow(in: app).waitForExistence(timeout: 10))
    }

    // The banner is gone: Machine > Undo Agent Session… takes the session back, and the list shows what it saved.
    @MainActor
    func testTheMachineMenuUndoesTheAgentSessionTheListShows() throws {
        let (name, list) = try snapshotsView()
        let agent = try UITestSupport.mcpSession(on: name)
        defer { agent.end() }
        try agent.call("vm_exec", ["vm": name, "argv": ["touch", "/root/agent-was-here"], "wait_seconds": 30])
        XCTAssertTrue(
            list.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS[c] %@", "session")).firstMatch
                .waitForExistence(timeout: 10))

        SnapshotsUITestSupport.machineMenu(of: app).menuItems["Undo Agent Session…"].click()
        let alert = app.sheets.firstMatch
        XCTAssertTrue(alert.waitForExistence(timeout: 5))
        alert.buttons["Undo Session"].click()

        XCTAssertTrue(
            list.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH %@", "Before undoing "))
                .firstMatch.waitForExistence(timeout: 120))
        XCTAssertTrue(UITestSupport.waitUntil(timeout: 120) { UITestSupport.status(of: name)?.state == .running })
        XCTAssertThrowsError(try UITestSupport.osmates("vm", "exec", name, "--", "test", "-e", "/root/agent-was-here"))
    }

    // A copy a crash left is gone at the next launch.
    @MainActor
    func testALaunchEmptiesQuickLooksFolder() throws {
        app.terminate()
        let stray = SnapshotsUITestSupport.quickLookFolder.appending(path: UUID().uuidString)
            .appending(path: "left behind.png")
        try FileManager.default.createDirectory(
            at: stray.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data([0x89, 0x50, 0x4E, 0x47]).write(to: stray)

        app = SnapshotsUITestSupport.launch()

        XCTAssertTrue(
            UITestSupport.waitUntil(timeout: 10) {
                !FileManager.default.fileExists(atPath: stray.path(percentEncoded: false))
            })
    }
}
