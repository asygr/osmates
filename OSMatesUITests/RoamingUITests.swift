import XCTest

// Roaming on a Mac with no store: Settings > Roaming checks a store before anything is sent, File > Move Machine Here…
// and Machine Settings' Roam Through… send to it, and the Machine menu's roaming items stay off for a machine that
// doesn't roam. Nothing reaches a store or the Keychain (ADR-0260 point 23).
final class RoamingUITests: UITestCase {
    private var app: XCUIApplication?
    private var made: [String] = []

    override func setUp() async throws {
        let status = try UITestSupport.osmates("status", "--json")
        try XCTSkipIf(Self.stores(in: status) > 0, "This Mac has a roaming store")
    }

    override func tearDown() async throws {
        for name in made {
            UITestSupport.remove(name)
        }
        await app?.terminate()
    }

    private static func stores(in status: String) -> Int {
        let report = try? JSONSerialization.jsonObject(with: Data(status.utf8)) as? [String: Any]
        let service = report?["status"] as? [String: Any]
        let roaming = service?["roaming"] as? [String: Any]
        return roaming?["stores"] as? Int ?? 0
    }

    @MainActor
    func testAddStoreChecksTheStoreBeforeSending() throws {
        let app = UITestSupport.launch()
        self.app = app
        _ = SettingsUITestSupport.open("Roaming", in: app)
        let toggle = app.descendants(matching: .any)["settings.roaming.checkpointAtShutdown"].firstMatch
        XCTAssertTrue(toggle.waitForExistence(timeout: 10))

        SettingsUITestSupport.click("settings.roaming.addStore", in: app)
        let sheet = app.descendants(matching: .any)["roaming.addStore"].firstMatch
        XCTAssertTrue(sheet.waitForExistence(timeout: 10))
        let add = sheet.buttons["roaming.addStore.add"]
        XCTAssertFalse(add.isEnabled)
        for (field, text) in [
            ("name", "bad name!"), ("endpoint", "https://minio.example.net"), ("region", "us-east-1"),
            ("bucket", "vms"), ("accessKeyID", "AKIAEXAMPLE"),
        ] {
            let control = sheet.textFields["roaming.addStore.\(field)"]
            control.click()
            control.typeText(text)
        }
        let secret = sheet.secureTextFields["roaming.addStore.secret"]
        secret.click()
        secret.typeText("example")
        XCTAssertFalse(add.isEnabled, "a name with a space and a !")

        let name = sheet.textFields["roaming.addStore.name"]
        UITestSupport.reveal(name, in: sheet)
        name.click()
        name.typeKey("a", modifierFlags: .command)
        name.typeText("ui-store")
        XCTAssertTrue(UITestSupport.waitUntil(timeout: 5) { add.isEnabled })

        let endpoint = sheet.textFields["roaming.addStore.endpoint"]
        endpoint.click()
        endpoint.typeKey("a", modifierFlags: .command)
        endpoint.typeText("https://storage.googleapis.com")
        XCTAssertTrue(UITestSupport.waitUntil(timeout: 5) { !add.isEnabled }, "a provider without conditional writes")

        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(sheet.waitForNonExistence(timeout: 5))
    }

    @MainActor
    func testMoveMachineHereWithoutAStoreOpensRoamingSettings() throws {
        let app = UITestSupport.launch()
        self.app = app
        _ = UITestSupport.library(of: app)
        let file = app.menuBars.menuBarItems["File"]
        file.click()
        file.menuItems["Move Machine Here…"].click()

        let sheet = app.descendants(matching: .any)["library.moveHereSheet"].firstMatch
        XCTAssertTrue(sheet.waitForExistence(timeout: 10))
        let settings = sheet.buttons["Roaming Settings…"]
        XCTAssertTrue(settings.waitForExistence(timeout: 15))
        settings.click()

        XCTAssertTrue(
            app.descendants(matching: .any)["settings.roaming.addStore"].firstMatch.waitForExistence(timeout: 10))
    }

    @MainActor
    func testAMachineRoamsThroughAStoreFromItsSettings() throws {
        let app = UITestSupport.launch()
        self.app = app
        let name = UITestSupport.uniqueName()
        made.append(name)
        let window = try MachineSettingsUITestSupport.open("General", of: name, in: app)

        let roam = MachineSettingsUITestSupport.element("settings.roaming.roam", in: window)
        XCTAssertTrue(roam.waitForExistence(timeout: 10))
        MachineSettingsUITestSupport.click(roam, in: window)
        let sheet = app.descendants(matching: .any)["settings.roaming.roamSheet"].firstMatch
        XCTAssertTrue(sheet.waitForExistence(timeout: 10))
        XCTAssertTrue(sheet.buttons["Roaming Settings…"].waitForExistence(timeout: 15))
        XCTAssertFalse(sheet.buttons["settings.roaming.roamThrough"].isEnabled)
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(sheet.waitForNonExistence(timeout: 5))
    }

    // Shown in the Machine menu, and off until the machine roams.
    @MainActor
    func testTheMachineMenusRoamingItemsAreOffForAMachineThatDoesntRoam() throws {
        let app = UITestSupport.launch()
        self.app = app
        let name = UITestSupport.uniqueName()
        made.append(name)
        try UITestSupport.createMachine(name)
        let row = app.row(name)
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        row.click()

        let menu = app.menuBars.menuBarItems["Machine"]
        menu.click()
        for title in ["Checkpoint Now", "Park…", "Move Here…"] {
            let item = menu.menuItems[title]
            XCTAssertTrue(item.exists, title)
            XCTAssertFalse(item.isEnabled, title)
        }
        app.typeKey(.escape, modifierFlags: [])
    }
}
