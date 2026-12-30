import AppKit
import XCTest

// A path is pasted into Go to Folder: Telex turns a typed "/Us" into "/Ú" (ADR-0047 point 16).
extension UITestSupport {
    // The Open panel's file or folder, then its Open, Choose or Insert; `byKeyboard` presses Return for it.
    @MainActor
    static func choose(
        _ url: URL, in app: XCUIApplication, byKeyboard: Bool = false, file: StaticString = #filePath,
        line: UInt = #line
    ) throws {
        let panel = try filePanel("open-panel", in: app, file: file, line: line)
        try goTo(url.path(percentEncoded: false), in: panel, of: app, file: file, line: line)
        try confirm(panel, byKeyboard: byKeyboard, file: file, line: line)
    }

    // The Save panel's folder and name, then Save, and Replace when the file is there; `byKeyboard` presses Return
    // for Save.
    @MainActor
    static func save(
        as url: URL, in app: XCUIApplication, replacing: Bool = false, byKeyboard: Bool = false,
        file: StaticString = #filePath, line: UInt = #line
    ) throws {
        let panel = try filePanel("save-panel", in: app, file: file, line: line)
        try goTo(
            url.deletingLastPathComponent().path(percentEncoded: false), in: panel, of: app, file: file, line: line)
        let name = panel.textFields["saveAsNameTextField"]
        try require(name.waitForExistence(timeout: 5), "the Save panel's name field", file: file, line: line)
        paste(url.lastPathComponent, into: name)
        try require(
            text(of: name) == url.lastPathComponent, "the name field reads \(text(of: name))", file: file, line: line)
        try confirm(panel, replacing: replacing, byKeyboard: byKeyboard, file: file, line: line)
    }

    // A sheet on a window, or a window of its own.
    @MainActor
    private static func filePanel(
        _ identifier: String, in app: XCUIApplication, file: StaticString, line: UInt
    ) throws -> XCUIElement {
        let panel = app.descendants(matching: .any).matching(identifier: identifier).firstMatch
        try require(panel.waitForExistence(timeout: 10), "the \(identifier)", file: file, line: line)
        return panel
    }

    @MainActor
    private static func goTo(
        _ path: String, in panel: XCUIElement, of app: XCUIApplication, file: StaticString, line: UInt
    ) throws {
        let goTo = app.descendants(matching: .any).matching(identifier: "GoToWindow").firstMatch
        // A panel still opening drops the keys.
        for _ in 0..<3 where !goTo.exists {
            panel.typeKey("g", modifierFlags: [.command, .shift])
            _ = goTo.waitForExistence(timeout: 5)
        }
        try require(goTo.exists, "Go to Folder", file: file, line: line)
        let field = goTo.descendants(matching: .any).matching(identifier: "PathTextField").firstMatch
        try require(field.waitForExistence(timeout: 5), "Go to Folder's path field", file: file, line: line)
        paste(path, into: field)
        try require(
            text(of: field) == path, "Go to Folder reads \(text(of: field)), not \(path)", file: file, line: line)
        field.typeKey(.return, modifierFlags: [])
        try require(goTo.waitForNonExistence(timeout: 10), "Go to Folder closes on \(path)", file: file, line: line)
    }

    @MainActor
    private static func confirm(
        _ panel: XCUIElement, replacing: Bool = false, byKeyboard: Bool = false, file: StaticString, line: UInt
    ) throws {
        let button = panel.buttons["OKButton"]
        try require(
            waitUntil(timeout: 10) { button.exists && button.isEnabled }, "the panel's default button is enabled",
            file: file, line: line)
        if byKeyboard {
            panel.typeKey(.return, modifierFlags: [])
        } else {
            button.click()
        }
        if replacing {
            // The panel's own sheet: an unscoped query also finds the Touch Bar's copy.
            let replace = panel.sheets.buttons["Replace"].firstMatch
            try require(replace.waitForExistence(timeout: 5), "the panel asks to replace", file: file, line: line)
            replace.click()
        }
        try require(panel.waitForNonExistence(timeout: 10), "the panel closes", file: file, line: line)
    }

    // The person's pasteboard items while a paste holds the pasteboard; UITestCase's teardown puts them back if a
    // failure stops the test mid-paste.
    @MainActor static var heldPasteboard: [[(NSPasteboard.PasteboardType, Data)]]?

    // The person's items, before a test or the app writes the pasteboard; restorePasteboard() puts them back.
    @MainActor
    static func holdPasteboard() {
        guard heldPasteboard == nil else { return }
        heldPasteboard = (NSPasteboard.general.pasteboardItems ?? []).map { item in
            item.types.compactMap { type in item.data(forType: type).map { (type, $0) } }
        }
    }

    // Through the pasteboard, which holds the person's items again after.
    @MainActor
    static func search(
        _ text: String, with field: XCUIElement, in app: XCUIApplication, file: StaticString = #filePath,
        line: UInt = #line
    ) {
        field.click()
        // A toolbar's search field grows out of its button before it takes the keys; until then Command-A is the list's.
        XCTAssertTrue(
            waitUntil(timeout: 5) { hasFocus(field, in: app) }, "the search has the focus", file: file, line: line)
        paste(text, into: field)
    }

    @MainActor
    static func paste(_ text: String, into field: XCUIElement) {
        let pasteboard = NSPasteboard.general
        holdPasteboard()
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        field.typeKey("a", modifierFlags: .command)
        field.typeKey("v", modifierFlags: .command)
        restorePasteboard()
    }

    @MainActor
    static func restorePasteboard() {
        guard let saved = heldPasteboard else { return }
        heldPasteboard = nil
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.writeObjects(
            saved.map { pairs in
                let item = NSPasteboardItem()
                for (type, data) in pairs {
                    item.setData(data, forType: type)
                }
                return item
            })
    }
}
