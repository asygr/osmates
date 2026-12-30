import SwiftUI

// The pieces a page is made of, on the window's own background: a bold title with its line and buttons, sections with a
// title of their own, and what the person should know in place (ADR-0231, ADR-0257).
struct PageHeading<Line: View, Detail: View, Actions: View>: View {
    let title: String
    @ViewBuilder let line: () -> Line
    @ViewBuilder let detail: () -> Detail
    @ViewBuilder let actions: () -> Actions

    // A name too long for the row puts the buttons under it, and a column too narrow for those one under another.
    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 16) {
                words
                    .fixedSize()
                Spacer(minLength: 0)
                buttons {
                    HStack(spacing: 12) { actions() }
                        .fixedSize()
                }
            }
            VStack(alignment: .leading, spacing: 16) {
                words
                buttons {
                    ButtonRow { actions() }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var words: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(verbatim: title)
                .font(.largeTitle.bold())
                .textSelection(.enabled)
                .accessibilityAddTraits(.isHeader)
            line()
                .font(.title3)
                .foregroundStyle(.secondary)
            detail()
                .foregroundStyle(.secondary)
        }
    }

    private func buttons(@ViewBuilder _ row: () -> some View) -> some View {
        GlassEffectContainer(spacing: 12) {
            row()
                .buttonStyle(.glass)
        }
        .controlSize(.extraLarge)
    }
}

// A pane's or a dialog's bold title and one line under it, leading.
struct PageTitle: View {
    let title: String
    var lead: String?
    // A dialog's is a step smaller than a pane's.
    var font = Font.title

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(verbatim: title)
                .font(font.bold())
                .accessibilityAddTraits(.isHeader)
            if let lead {
                Text(verbatim: lead)
                    .font(.title3)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct PageSection<Content: View>: View {
    private let title: String
    private let content: Content

    init(_ title: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(verbatim: title)
                .font(.title3.bold())
                .accessibilityAddTraits(.isHeader)
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
    }
}

// Its symbol, what it says, and the button that does something about it.
struct Notice<Actions: View>: View {
    private let symbol: String
    private let isWarning: Bool
    private let title: String?
    private let text: String?
    private let identifier: String
    private let actions: Actions

    init(
        symbol: String, title: String? = nil, text: String?, identifier: String = "",
        @ViewBuilder actions: () -> Actions = { EmptyView() }
    ) {
        self.init(symbol, isWarning: false, title, text, identifier, actions())
    }

    init(
        warning symbol: String, title: String? = nil, text: String?, identifier: String = "",
        @ViewBuilder actions: () -> Actions = { EmptyView() }
    ) {
        self.init(symbol, isWarning: true, title, text, identifier, actions())
    }

    private init(
        _ symbol: String, isWarning: Bool, _ title: String?, _ text: String?, _ identifier: String, _ actions: Actions
    ) {
        self.symbol = symbol
        self.isWarning = isWarning
        self.title = title
        self.text = text
        self.identifier = identifier
        self.actions = actions
    }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 16) {
                words
                    .frame(minWidth: 240, maxWidth: .infinity, alignment: .leading)
                actions
            }
            VStack(alignment: .leading, spacing: 8) {
                words
                actions
            }
        }
        .controlSize(.large)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(identifier)
    }

    private var words: some View {
        Label {
            VStack(alignment: .leading, spacing: 2) {
                if let title {
                    Text(verbatim: title)
                        .font(.headline)
                }
                if let text {
                    Text(verbatim: text)
                        .foregroundStyle(title == nil ? .primary : .secondary)
                }
            }
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: symbol)
                .font(.title3)
                .symbolRenderingMode(isWarning ? .multicolor : .hierarchical)
                .foregroundStyle(isWarning ? .primary : .secondary)
                .accessibilityHidden(true)
        }
        // Combined, selectable text loses its words.
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isStaticText)
        .accessibilityLabel(Text(verbatim: [title, text].compactMap(\.self).joined(separator: ", ")))
    }
}

struct CopyButton: View {
    let text: String
    let help: String

    var body: some View {
        Button {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
        } label: {
            Label(String(localized: "Copy", bundle: .module), systemImage: "square.on.square")
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.borderless)
        .help(help)
    }
}
