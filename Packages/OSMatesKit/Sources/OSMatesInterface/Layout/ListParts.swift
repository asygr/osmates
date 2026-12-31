import AppKit
import SwiftUI

extension View {
    // A page that is one list, on the window's own background from the toolbar down (ADR-0256, ADR-0259).
    func pageList() -> some View {
        listStyle(.inset)
            .scrollContentBackground(.hidden)
            .contentMargins(.horizontal, 12, for: .scrollContent)
    }

    // On macOS 27, a click on a list can leave the keyboard where it was, and Return and Delete then act on what the
    // person clicked before.
    func takesKeyboardOnClick() -> some View {
        modifier(ClickFocus())
    }
}

// A section's title as a row of its own, which scrolls with the rows under it.
struct ListHeading: View {
    let title: String

    init(_ title: String) {
        self.title = title
    }

    var body: some View {
        Text(verbatim: title)
            .font(.title3.bold())
            .padding(.top, 14)
            .padding(.bottom, 2)
            .listRowSeparator(.hidden)
            .accessibilityAddTraits(.isHeader)
    }
}

// One item of a short list: its symbol, its name over what it says, and what stands at the trailing side.
struct ItemRow<Title: View, Detail: View, Control: View>: View {
    let symbol: String
    @ViewBuilder let title: () -> Title
    @ViewBuilder let detail: () -> Detail
    @ViewBuilder let control: () -> Control

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: symbol)
                .font(.title3)
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                title()
                    .font(.headline)
                detail()
                    .foregroundStyle(.secondary)
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            control()
                .controlSize(.large)
        }
    }
}

private struct ClickFocus: ViewModifier {
    @FocusState private var isFocused: Bool

    func body(content: Content) -> some View {
        content
            .focused($isFocused)
            .simultaneousGesture(
                TapGesture().onEnded {
                    if !clickedTheFieldBeingEdited { isFocused = true }
                })
    }

    // A row's name, being renamed.
    private var clickedTheFieldBeingEdited: Bool {
        guard let window = NSApp.keyWindow, let editor = window.firstResponder as? NSTextView, editor.isFieldEditor
        else { return false }
        return editor.bounds.contains(editor.convert(window.mouseLocationOutsideOfEventStream, from: nil))
    }
}
