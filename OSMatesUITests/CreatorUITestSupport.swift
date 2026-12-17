import XCTest

enum CreatorUITestSupport {
    @MainActor
    static func open(_ app: XCUIApplication) {
        XCTAssertTrue(app.buttons["toolbar.newMachine"].waitForExistence(timeout: 10))
        app.typeKey("n", modifierFlags: .command)
        XCTAssertTrue(app.sheets.firstMatch.waitForExistence(timeout: 5))
    }

    @MainActor
    static func element(_ identifier: String, in app: XCUIApplication) -> XCUIElement {
        app.sheets.firstMatch.descendants(matching: .any)[identifier].firstMatch
    }

    // A choice's row in the list and, where the row has more than one, what its form's pop-up calls it (ADR-0258).
    private static let choices: [String: (row: String, variant: String?)] = [
        "debian-13": ("Debian", "Server"), "debian-13-desktop": ("Debian", "Desktop"),
        "ubuntu-26.04": ("Ubuntu", "Server"), "ubuntu-26.04-desktop": ("Ubuntu", "Desktop"),
        "ubuntu-26.04-server-iso": ("Ubuntu", "Server from Its ISO"), "fedora-44": ("Fedora", "Server"),
        "fedora-44-workstation-iso": ("Fedora", "Desktop"), "omarchy": ("Omarchy", nil),
        "linux": ("linux-file", "Disk Image"), "linux-iso": ("linux-file", "ISO File"),
    ]

    @MainActor
    static func row(of choice: String, in app: XCUIApplication) -> XCUIElement {
        element("creator.system.\(choices[choice]?.row ?? choice)", in: app)
    }

    // The choice's row, whose form shows at once, then its edition.
    @MainActor
    static func choose(_ choice: String, in app: XCUIApplication) {
        let row = row(of: choice, in: app)
        XCTAssertTrue(row.waitForExistence(timeout: 5), choice)
        UITestSupport.reveal(row, in: app.sheets.firstMatch)
        row.click()
        XCTAssertTrue(app.textFields["creator.name"].waitForExistence(timeout: 5))
        if let variant = choices[choice]?.variant {
            chooseVariant(variant, in: app)
        }
    }

    @MainActor
    static func chooseVariant(_ variant: String, in app: XCUIApplication) {
        let picker = app.sheets.firstMatch.popUpButtons["creator.variant"]
        XCTAssertTrue(picker.waitForExistence(timeout: 5), variant)
        guard picker.value as? String != variant else { return }
        picker.click()
        picker.menuItems[variant].click()
        XCTAssertEqual(picker.value as? String, variant)
    }

    // Customize… and Done, which goes back to the page.
    @MainActor
    static func customize(_ app: XCUIApplication, _ change: () throws -> Void) rethrows {
        let open = app.buttons["creator.customize"]
        UITestSupport.reveal(open, in: app.sheets.firstMatch)
        open.click()
        XCTAssertTrue(app.textFields["creator.hostName"].waitForExistence(timeout: 5))
        try change()
        app.buttons["creator.customize.done"].click()
        XCTAssertTrue(app.textFields["creator.name"].waitForExistence(timeout: 5))
    }

    @MainActor
    static func name(_ name: String, in app: XCUIApplication) {
        type(name, into: app.textFields["creator.name"], in: app)
    }

    @MainActor
    static func type(_ text: String, into field: XCUIElement, in app: XCUIApplication) {
        UITestSupport.reveal(field, in: app.sheets.firstMatch)
        field.click()
        field.typeKey("a", modifierFlags: .command)
        field.typeText(text)
    }

    @MainActor
    static func password(_ password: String, in app: XCUIApplication) {
        for field in ["creator.password", "creator.confirmation"] {
            let secure = app.secureTextFields[field]
            UITestSupport.reveal(secure, in: app.sheets.firstMatch)
            secure.click()
            secure.typeText(password)
        }
    }

    // Create waits for the space osmatesd measures.
    @MainActor
    static func create(_ machine: String, in app: XCUIApplication, timeout: TimeInterval = 30) {
        let create = app.buttons["creator.create"]
        XCTAssertTrue(UITestSupport.waitUntil(timeout: timeout) { create.isEnabled })
        create.click()
        XCTAssertTrue(app.row(machine).waitForExistence(timeout: 10))
        XCTAssertTrue(app.sheets.firstMatch.waitForNonExistence(timeout: 10))
    }

    @MainActor
    static func problem(_ words: String, in app: XCUIApplication) -> XCUIElement {
        app.sheets.firstMatch.staticTexts[words]
    }

    // The build's osmatesd, which `osmates status` names as the app does.
    static func daemonProcess() throws -> pid_t {
        let status = try UITestSupport.osmates("status")
        return try XCTUnwrap(status.firstMatch(of: /pid (\d+)/).flatMap { pid_t($0.output.1) }, status)
    }
}
