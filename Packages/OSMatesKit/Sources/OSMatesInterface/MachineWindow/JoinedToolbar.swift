import AppKit

extension NSWindow {
    public var joinsToolbar: Bool { styleMask.contains(.fullSizeContentView) }

    // The content runs up under the toolbar, as one surface with it, or back to below it; the window keeps its frame
    // (ADR-0256).
    public func joinToolbar(_ isJoined: Bool) {
        guard isJoined != joinsToolbar else { return }
        let before = frame
        if isJoined {
            styleMask.insert(.fullSizeContentView)
        } else {
            styleMask.remove(.fullSizeContentView)
        }
        titlebarAppearsTransparent = isJoined
        titlebarSeparatorStyle = isJoined ? .none : .automatic
        if !styleMask.contains(.fullScreen), frame != before {
            setFrame(before, display: true)
        }
    }
}
