import AppKit

extension NSWindow {
    // A sheet begun on a window that shows one waits behind it until it ends, so a question goes on the one in front.
    public var frontmostSheet: NSWindow {
        attachedSheet?.frontmostSheet ?? self
    }
}
