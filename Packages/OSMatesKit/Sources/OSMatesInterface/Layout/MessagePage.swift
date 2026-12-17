import SwiftUI

// A page with nothing to show but what it says: its symbol, a bold title, one line, and extra large buttons with one
// prominent (ADR-0231, ADR-0256).
struct MessagePage<Actions: View, Footer: View>: View {
    private let symbol: String?
    private let title: String
    private let text: String?
    private let isOverScreen: Bool
    private let actions: Actions
    private let footer: Footer

    init(
        symbol: String?, title: String, text: String?, isOverScreen: Bool = false,
        @ViewBuilder actions: () -> Actions = { EmptyView() }, @ViewBuilder footer: () -> Footer = { EmptyView() }
    ) {
        self.symbol = symbol
        self.title = title
        self.text = text
        self.isOverScreen = isOverScreen
        self.actions = actions()
        self.footer = footer()
    }

    // In a window too short for it, down to the smallest a machine's window takes, the page scrolls.
    var body: some View {
        ViewThatFits(in: .vertical) {
            page
            // containerRelativeFrame here widens the scroll view on every layout pass while scroll bars always show.
            ScrollView { page }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var page: some View {
        VStack(spacing: 20) {
            if let symbol {
                Image(systemName: symbol)
                    .font(.largeTitle)
                    .imageScale(.large)
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
            VStack(spacing: 6) {
                Text(verbatim: title)
                    .font(.largeTitle.bold())
                    .accessibilityAddTraits(.isHeader)
                if let text {
                    Text(verbatim: text)
                        .font(.title3)
                        // The secondary color is too faint over a dark screen in a light window.
                        .foregroundStyle(isOverScreen ? .primary : .secondary)
                        .textSelection(.enabled)
                }
            }
            .multilineTextAlignment(.center)
            .frame(maxWidth: 520)
            GlassEffectContainer {
                ButtonRow(alignment: .center) {
                    actions
                }
                .buttonStyle(.glass)
            }
            .controlSize(.extraLarge)
            footer
        }
        .frame(maxWidth: .infinity)
        .scenePadding()
    }
}
