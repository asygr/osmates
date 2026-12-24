import XCTest

// Files and terminals of the demo's machines, as a person uses them.
final class GuestTests: XCTestCase {
    override func setUp() async throws { continueAfterFailure = false }

    @MainActor private func launch(_ scene: String) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-scene", scene]
        app.launch()
        return app
    }

    // Kept with the results, to look at.
    @MainActor private func keep(_ name: String) {
        let picture = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        picture.name = name
        picture.lifetime = .keepAlways
        add(picture)
    }

    @MainActor private func button(_ label: String, in app: XCUIApplication) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", label)).firstMatch
    }

    @MainActor func testAFolderOpensFromTheMachinesPage() throws {
        let app = launch("machine")
        let files = button("Files", in: app)
        XCTAssertTrue(files.waitForExistence(timeout: 20))
        files.tap()
        let downloads = button("Downloads", in: app)
        XCTAssertTrue(downloads.waitForExistence(timeout: 20))
        downloads.tap()
        XCTAssertTrue(button("build.log", in: app).waitForExistence(timeout: 20))
        XCTAssertTrue(app.navigationBars["Downloads"].firstMatch.exists)
        keep("files")
    }

    @MainActor func testADownloadedFileCanBeShared() throws {
        let app = launch("files")
        let file = button("build.log", in: app)
        XCTAssertTrue(file.waitForExistence(timeout: 20))
        file.tap()
        XCTAssertTrue(app.otherElements["ActivityListView"].firstMatch.waitForExistence(timeout: 20))
        keep("files-share")
    }

    @MainActor func testATransferCanBeCancelled() throws {
        let app = launch("filesSending")
        let cancel = app.buttons["Cancel"].firstMatch
        XCTAssertTrue(cancel.waitForExistence(timeout: 20))
        // A transfer waits first.
        let sending = app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'Sending'")).firstMatch
        XCTAssertTrue(sending.waitForExistence(timeout: 20))
        keep("files-sending")
        cancel.tap()
        app.buttons["Cancel"].firstMatch.tap()
        let isGone = expectation(for: NSPredicate(format: "exists == false"), evaluatedWith: cancel)
        wait(for: [isGone], timeout: 20)
    }

    @MainActor func testAFailedTransferCanBeTriedAgain() throws {
        let app = launch("filesTransferFailed")
        XCTAssertTrue(app.buttons["Try Again"].firstMatch.waitForExistence(timeout: 20))
        XCTAssertTrue(app.buttons["Remove"].firstMatch.exists)
        keep("files-failed")
    }

    @MainActor func testEachStateOfAFolderSaysWhatToDo() throws {
        for (scene, title) in [
            ("filesEmpty", "Empty Folder"), ("filesGone", "It was moved, renamed or deleted in the machine."),
            ("filesFailed", "Can’t Show the Files"),
            ("filesNoAgent", "OSMates Agent doesn’t run in the machine. Wait a moment, or install it there."),
            ("filesNotSignedIn", "Nobody is signed in to the machine. Sign in, then try again."),
            ("filesMachineOff", "The machine is off. Start it, then try again."),
        ] {
            let app = launch(scene)
            XCTAssertTrue(app.staticTexts[title].firstMatch.waitForExistence(timeout: 20), scene)
            keep(scene)
        }
    }

    @MainActor func testACommandRunsInAShell() throws {
        let app = launch("terminal")
        XCTAssertTrue(app.buttons["Hide Keyboard"].firstMatch.waitForExistence(timeout: 20))
        app.typeText("whoami\n")
        let terminal = app.descendants(matching: .any)["Terminal"].firstMatch
        XCTAssertTrue(terminal.waitForExistence(timeout: 20))
        keep("terminal")
        app.typeText("exit\n")
        XCTAssertTrue(app.buttons["New Shell"].firstMatch.waitForExistence(timeout: 20))
        keep("terminal-ended")
        app.buttons["New Shell"].firstMatch.tap()
        XCTAssertTrue(app.buttons["Hide Keyboard"].firstMatch.waitForExistence(timeout: 20))
    }

    @MainActor func testAShellStaysWhileAnotherPageIsOpen() throws {
        let app = launch("machine")
        let row = button("Terminal", in: app)
        XCTAssertTrue(row.waitForExistence(timeout: 20))
        row.tap()
        XCTAssertTrue(app.buttons["Hide Keyboard"].firstMatch.waitForExistence(timeout: 20))
        app.navigationBars.buttons.element(boundBy: 0).tap()
        let open = app.buttons.matching(NSPredicate(format: "label == 'Terminal, Open'")).firstMatch
        XCTAssertTrue(open.waitForExistence(timeout: 20))
        open.tap()
        app.buttons["Close Terminal"].firstMatch.tap()
        XCTAssertTrue(app.buttons["Terminal"].firstMatch.waitForExistence(timeout: 20))
    }

    @MainActor func testEachStateOfATerminalSaysWhatToDo() throws {
        for (scene, title) in [
            ("terminalConnecting", "Connecting…"), ("terminalFailed", "No Shell Opened"),
            ("terminalNoAgent", "OSMates Agent doesn’t run"), ("terminalSSHOff", "SSH is off."),
            ("terminalMachineOff", "The Machine Is Off"), ("terminalNewKeys", "The Machine Has New SSH Keys"),
            ("terminalLost", "Disconnected"),
        ] {
            let app = launch(scene)
            let words = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH %@", title))
            XCTAssertTrue(words.firstMatch.waitForExistence(timeout: 20), scene)
            keep(scene)
        }
    }
}
