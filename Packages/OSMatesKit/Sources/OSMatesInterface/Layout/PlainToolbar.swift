import SwiftUI

extension View {
    // A page and the toolbar as one surface (ADR-0257): an inactive window draws a line under the toolbar at all times,
    // and this one only while something is scrolled under it. Once per scroll view.
    func plainToolbar() -> some View {
        modifier(PlainToolbar())
    }
}

private struct PlainToolbar: ViewModifier {
    @State private var isScrolled = false

    func body(content: Content) -> some View {
        content
            .onScrollGeometryChange(for: Bool.self) {
                $0.contentOffset.y + $0.contentInsets.top > 1
            } action: {
                isScrolled = $1
            }
            .toolbarBackgroundVisibility(isScrolled ? .automatic : .hidden, for: .windowToolbar)
    }
}
