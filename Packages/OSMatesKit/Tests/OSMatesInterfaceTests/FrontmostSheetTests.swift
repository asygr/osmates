import AppKit
import Testing

@testable import OSMatesInterface

// An alert a sheet's button asks goes on that sheet: begun on the window under it, it would wait for the sheet to end.
@MainActor
@Suite struct FrontmostSheetTests {
    final class Window: NSWindow {
        var shownSheet: NSWindow?

        override var attachedSheet: NSWindow? { shownSheet }
    }

    static func window() -> Window {
        let window = Window(
            contentRect: NSRect(x: 0, y: 0, width: 400, height: 300), styleMask: [.titled], backing: .buffered,
            defer: true)
        window.isReleasedWhenClosed = false
        return window
    }

    @Test func anAlertGoesOnTheSheetInFront() {
        let library = Self.window()
        #expect(library.frontmostSheet === library)

        let moveHere = Self.window()
        library.shownSheet = moveHere
        let question = Self.window()
        moveHere.shownSheet = question

        #expect(library.frontmostSheet === question)
    }
}
