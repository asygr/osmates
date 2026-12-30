import XCTest

// A Debug helper dials with a second identity, so this Mac pairs with itself (ADR-0279). Both of the app's
// sheets live in Settings > Remote, one window that shows one sheet at a time, so `osmates remote pair` is the other
// Mac of each test. Escape closes either sheet once it says Done, and keeps the pairing.
final class PairingUITests: UITestCase {
    private static let helperDomain = "com.osmates.OSMates.Remote"
    private static let testIdentity = "OSMates device (UI test)"
    private static let testName = "OSMates UI test"
    private var app: XCUIApplication?
    private var other: RemoteUITestSupport.PairingCommand?
    private var pairsWithItself = false

    override func setUp() async throws {
        let status = try UITestSupport.osmates("remote", "status")
        try XCTSkipIf(status.contains("This Network is on"), "This Network is on")
        let paired = try RemoteUITestSupport.pairedNames()
        try XCTSkipIf(!(paired.paired + paired.reached).isEmpty, "a Mac is paired")
        restoresDefault(Self.helperDomain, "OSMATES_REMOTE_TEST_OUTGOING_IDENTITY")
        restoresDefault(Self.helperDomain, "OSMATES_REMOTE_TEST_OUTGOING_NAME")
        try Self.defaults(
            "write", Self.helperDomain, "OSMATES_REMOTE_TEST_OUTGOING_IDENTITY", "-string", Self.testIdentity)
        try Self.defaults("write", Self.helperDomain, "OSMATES_REMOTE_TEST_OUTGOING_NAME", "-string", Self.testName)
        pairsWithItself = true
        _ = try UITestSupport.osmates("remote", "set", "network", "on")
    }

    override func tearDown() async throws {
        other?.end()
        await app?.terminate()
        // XCTest tears a skipped test down too, and the pairings are then the person's.
        guard pairsWithItself else { return }
        _ = try? UITestSupport.osmates("remote", "unpair", Self.testName)
        if let reached = try? RemoteUITestSupport.pairedNames().reached.first {
            _ = try? UITestSupport.osmates("remote", "unpair", reached)
        }
        _ = try? UITestSupport.osmates("remote", "set", "network", "off")
    }

    private static func defaults(_ arguments: String...) throws {
        let process = Process()
        process.executableURL = URL(filePath: "/usr/bin/defaults")
        process.arguments = arguments
        try process.run()
        process.waitUntilExit()
    }

    // Pair a Mac…: this Mac waits, then asks whether the other Mac shows the same number.
    @MainActor
    func testPairAMacAsksAboutTheNumberTheOtherMacShows() throws {
        let app = UITestSupport.launch()
        self.app = app
        SettingsUITestSupport.open("Remote", in: app)
        openPairAMac(app)

        let other = try RemoteUITestSupport.PairingCommand(["remote", "pair", "--to", "127.0.0.1"])
        self.other = other
        let digits = try XCTUnwrap(other.digits(timeout: 30), other.text)
        let shown = SettingsUITestSupport.element("deviceQuestion.digits", in: app)
        XCTAssertTrue(shown.waitForExistence(timeout: 10))
        XCTAssertEqual(Self.digits(of: shown), digits)
        other.send("y")
        app.buttons["deviceQuestion.allow"].firstMatch.click()
        XCTAssertTrue(SettingsUITestSupport.element("addDevice.added", in: app).waitForExistence(timeout: 10))
        XCTAssertTrue(other.waitFor("Paired with", timeout: 10), other.text)
        XCTAssertTrue(try RemoteUITestSupport.pairedNames().paired.contains(Self.testName))
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(
            UITestSupport.waitUntil(timeout: 10) { !SettingsUITestSupport.element("addDevice.sheet", in: app).exists },
            "Escape closes it once it says Done")
        XCTAssertTrue(try RemoteUITestSupport.pairedNames().paired.contains(Self.testName), "the pairing stays")
        XCTAssertTrue(
            UITestSupport.waitUntil(timeout: 10) {
                SettingsUITestSupport.window(of: app).descendants(matching: .any)
                    .matching(UITestSupport.texts("BEGINSWITH", Self.testName)).firstMatch.exists
            }, "the pane lists the paired Mac")
    }

    // Connect to a Mac…: this Mac shows the number the other one's command prints, whose question opens in a window.
    @MainActor
    func testConnectToAMacShowsTheNumberToCompare() throws {
        let other = try RemoteUITestSupport.PairingCommand(["remote", "pair"])
        self.other = other
        XCTAssertTrue(other.waitFor("This Mac waits until", timeout: 30), other.text)
        let app = UITestSupport.launch()
        self.app = app
        SettingsUITestSupport.open("Remote", in: app)
        connect(app)
        let shown = SettingsUITestSupport.element("connect.digits", in: app)
        XCTAssertTrue(shown.waitForExistence(timeout: 30))
        XCTAssertEqual(Self.digits(of: shown), other.digits(timeout: 30), other.text)

        app.buttons["connect.match"].firstMatch.click()
        let allow = app.buttons["deviceQuestion.allow"].firstMatch
        XCTAssertTrue(allow.waitForExistence(timeout: 10), "the question opens in a window of its own")
        allow.click()
        XCTAssertTrue(other.waitFor("Paired with", timeout: 30), other.text)
        XCTAssertTrue(SettingsUITestSupport.element("connect.kept", in: app).waitForExistence(timeout: 10))
        let devices = try UITestSupport.osmates("remote", "devices")
        XCTAssertTrue(devices.contains("127.0.0.1"), devices)
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(
            UITestSupport.waitUntil(timeout: 10) { !SettingsUITestSupport.element("connect.sheet", in: app).exists },
            "Escape closes it once it says Done")
        XCTAssertFalse(try RemoteUITestSupport.pairedNames().reached.isEmpty, "the pairing stays")
    }

    // Escape ends either sheet, and with it the pairing it began.
    @MainActor
    func testEscapeEndsAPairingThatHasBegun() throws {
        let app = UITestSupport.launch()
        self.app = app
        SettingsUITestSupport.open("Remote", in: app)
        openPairAMac(app)
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(
            UITestSupport.waitUntil(timeout: 10) { !SettingsUITestSupport.element("addDevice.sheet", in: app).exists })
        let joining = try RemoteUITestSupport.PairingCommand(["remote", "pair", "--to", "127.0.0.1"])
        self.other = joining
        XCTAssertNil(joining.digits(timeout: 10), "no window is open to pair with: \(joining.text)")
        joining.end()

        let host = try RemoteUITestSupport.PairingCommand(["remote", "pair"])
        self.other = host
        XCTAssertTrue(host.waitFor("This Mac waits until", timeout: 30), host.text)
        connect(app)
        XCTAssertTrue(SettingsUITestSupport.element("connect.digits", in: app).waitForExistence(timeout: 30))
        app.buttons["connect.close"].firstMatch.click()
        XCTAssertTrue(
            UITestSupport.waitUntil(timeout: 10) { !SettingsUITestSupport.element("connect.sheet", in: app).exists })
        host.end()
        let names = try RemoteUITestSupport.pairedNames()
        XCTAssertTrue(names.paired.isEmpty && names.reached.isEmpty)
    }

    @MainActor
    private func openPairAMac(_ app: XCUIApplication) {
        let pair = SettingsUITestSupport.element("settings.remote.pair", in: app)
        XCTAssertTrue(UITestSupport.waitUntil(timeout: 30) { pair.isEnabled })
        SettingsUITestSupport.click("settings.remote.pair", in: app)
        XCTAssertTrue(
            SettingsUITestSupport.element("addDevice.address.localNetwork", in: app).waitForExistence(timeout: 10))
    }

    @MainActor
    private func connect(_ app: XCUIApplication) {
        SettingsUITestSupport.click("settings.remote.connect", in: app)
        let address = app.textFields["connect.address"].firstMatch
        XCTAssertTrue(address.waitForExistence(timeout: 10))
        address.click()
        address.typeText("127.0.0.1")
        app.buttons["connect.connect"].firstMatch.click()
    }

    @MainActor
    private static func digits(of element: XCUIElement) -> String {
        UITestSupport.text(of: element).filter(\.isNumber)
    }
}
