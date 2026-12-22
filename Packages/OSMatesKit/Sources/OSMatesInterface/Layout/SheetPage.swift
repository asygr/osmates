import AppKit
import SwiftUI

// A question with a few lines, and one with a form.
enum SheetWidth {
    static let narrow: CGFloat = 480
    static let regular: CGFloat = 540
}

// A dialog's content and its floating buttons: as tall as what it holds, also as that grows, and scrolling once the
// screen, or the window a sheet hangs from, has no more room. A notice stays above the buttons however far the content
// scrolled (ADR-0259).
struct SheetPage<Content: View, Notice: View, Leading: View, Buttons: View>: View {
    private let width: CGFloat
    private let isWindow: Bool
    private let content: Content
    private let notice: Notice
    private let leading: Leading
    private let buttons: Buttons
    @State private var contentHeight: CGFloat?
    @State private var barHeight: CGFloat = 0

    init(
        width: CGFloat = SheetWidth.regular, isWindow: Bool = false, @ViewBuilder content: () -> Content,
        @ViewBuilder notice: () -> Notice = { EmptyView() }, @ViewBuilder leading: () -> Leading = { EmptyView() },
        @ViewBuilder buttons: () -> Buttons
    ) {
        self.width = width
        self.isWindow = isWindow
        self.content = content()
        self.notice = notice()
        self.leading = leading()
        self.buttons = buttons()
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                content
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .scenePadding([.horizontal, .top])
            .padding(.bottom, 4)
            .onGeometryChange(for: CGFloat.self) {
                $0.size.height
            } action: {
                contentHeight = $0
            }
        }
        .scrollBounceBehavior(.basedOnSize)
        .safeAreaBar(edge: .bottom) {
            VStack(alignment: .leading, spacing: 12) {
                notice
                    .scenePadding(.horizontal)
                ActionBar {
                    leading
                } buttons: {
                    buttons
                }
            }
            .padding(.top, 8)
            .onGeometryChange(for: CGFloat.self) {
                $0.size.height
            } action: {
                barHeight = $0
            }
        }
        .frame(minWidth: width, idealWidth: width, maxWidth: width)
        // A sheet follows its ideal height as it changes, and where the system makes it shorter the content scrolls
        // under the buttons. `.presentationSizing(.fitted)` would size it once, as it opens. A window of its own sizes
        // to its content's minimum, so it holds the whole height.
        .frame(minHeight: isWindow ? height : nil, idealHeight: height, maxHeight: height)
    }

    private var height: CGFloat? {
        contentHeight.map { min($0 + barHeight, Self.tallest) }
    }

    // A window's title bar and the menu bar stay in reach.
    private static var tallest: CGFloat {
        (NSScreen.main?.visibleFrame.height ?? 800) * 0.9
    }
}
