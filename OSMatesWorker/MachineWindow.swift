import AppKit

// The machine's window, which tells whether its display has the focus, for capturing the keyboard, and keeps the
// display's size as its toolbar comes or goes (ADR-0048).
final class MachineWindow: NSWindow {
    var firstResponderChanged: ((NSResponder?) -> Void)?
    var keepingContentSize: ((() -> Void) -> Void)?

    override func makeFirstResponder(_ responder: NSResponder?) -> Bool {
        let made = super.makeFirstResponder(responder)
        firstResponderChanged?(firstResponder)
        return made
    }

    // AppKit gives or takes the toolbar's whole height, of which the title bar already had a part.
    override func toggleToolbarShown(_ sender: Any?) {
        guard let keepingContentSize else { return super.toggleToolbarShown(sender) }
        keepingContentSize { super.toggleToolbarShown(sender) }
    }
}
