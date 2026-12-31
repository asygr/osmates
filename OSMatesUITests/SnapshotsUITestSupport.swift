import OSMatesDomain
import OSMatesPresentation
import XCTest

// A machine's Snapshots view in the library and what its table shows (ADR-0155 point 10).
@MainActor
enum SnapshotsUITestSupport {
    // macOS 27.0.1 names the panel "Quick Look", and its preview after the file.
    @MainActor
    static func quickLook(of snapshot: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any)["Image Preview: \(snapshot).png"]
    }

    // The app with the inspector shown, which the library keeps from the last run, through the argument domain.
    static func launch() -> XCUIApplication {
        let app = UITestSupport.application()
        app.launchArguments += ["-\(LibraryNavigation.inspectorKey)", "YES"]
        app.launch()
        return app
    }

    // Snapshots "clean" (stopped), "warm" (running, with a screen), "paused" (crash-consistent); it runs on return.
    static func machineWithSnapshots(_ name: String) throws {
        try UITestSupport.createMachine(name, display: true)
        try UITestSupport.osmates("snapshot", "create", name, "--name", "clean")
        try UITestSupport.osmates("vm", "start", name, "--wait", "agent")
        try UITestSupport.osmates("snapshot", "create", name, "--name", "warm")
        try UITestSupport.osmates("vm", "pause", name)
        try UITestSupport.osmates("snapshot", "create", name, "--name", "paused")
        try UITestSupport.osmates("vm", "resume", name)
    }

    // The machine selected and its Snapshots view shown with View > Snapshots ⌘2.
    static func list(of name: String, in app: XCUIApplication) -> XCUIElement {
        let row = app.row(name)
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        row.click()
        app.typeKey("2", modifierFlags: .command)
        let list = app.outlines["snapshots.list"]
        XCTAssertTrue(list.waitForExistence(timeout: 10))
        return list
    }

    // The row whose words begin with the snapshot's name.
    static func row(_ snapshot: String, in list: XCUIElement) -> XCUIElement {
        list.outlineRows.containing(named(snapshot)).firstMatch
    }

    // What a row reads: the name, when it was taken, what it holds besides the disk, what took it, Kept and its size.
    static func words(_ snapshot: String, in list: XCUIElement) -> XCUIElement {
        list.descendants(matching: .any).matching(named(snapshot)).firstMatch
    }

    private static func named(_ snapshot: String) -> NSPredicate {
        NSPredicate(format: "label BEGINSWITH %@", "\(snapshot), ")
    }

    static func snapshots(of machine: String) throws -> [SnapshotDetails] {
        let decoder = PublishedJSON.decoder()
        return try decoder.decode(
            [SnapshotDetails].self, from: Data(UITestSupport.osmates("snapshot", "list", machine, "--json").utf8))
    }

    // Oldest first, as the command line lists them.
    static func names(of machine: String) -> [String] {
        (try? snapshots(of: machine).map(\.record.name)) ?? []
    }

    // Where the app keeps a snapshot's screen while Quick Look shows it, and empties at launch.
    static var quickLookFolder: URL {
        FileManager.default.temporaryDirectory
            .appending(path: UITestSupport.appDomain, directoryHint: .isDirectory)
            .appending(path: "Snapshot Screens", directoryHint: .isDirectory)
    }

    static var quickLookCopies: [String] {
        (try? FileManager.default.contentsOfDirectory(atPath: quickLookFolder.path(percentEncoded: false))) ?? []
    }

    // The library's Machine menu, open, which a test closes with Escape.
    static func machineMenu(of app: XCUIApplication) -> XCUIElement {
        let menu = app.menuBars.menuBarItems["Machine"]
        menu.click()
        return menu
    }
}
