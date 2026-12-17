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
    private let content: Content
    private let notice: Notice
    private let leading: Leading
    private let buttons: Buttons
    @State private var contentHeight: CGFloat?
    @State private var barHeight: CGFloat = 0

    init(
        width: CGFloat = SheetWidth.regular, @ViewBuilder content: () -> Content,
        @ViewBuilder notice: () -> Notice = { EmptyView() }, @ViewBuilder leading: () -> Leading = { EmptyView() },
        @ViewBuilder buttons: () -> Buttons
    ) {
        self.width = width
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
        // Its ideal height sizes the sheet; where the system makes the sheet shorter, the content scrolls and the
        // buttons stay.
        .frame(
            idealHeight: contentHeight.map { min($0 + barHeight, Self.tallest) },
            maxHeight: contentHeight.map { min($0 + barHeight, Self.tallest) }
        )
        .presentationSizing(.fitted)
    }

    // A window's title bar and the menu bar stay in reach.
    private static var tallest: CGFloat {
        (NSScreen.main?.visibleFrame.height ?? 800) * 0.9
    }
}
