import OSMatesMobilePresentation
import SwiftTerm
import SwiftUI

// The keys a shell needs and the keyboard on screen lacks.
struct TerminalKeyRow: View {
    let session: TerminalSession

    private struct Key: Identifiable {
        var title: String
        var name: LocalizedStringResource
        var stroke: Keystroke
        var symbol: String?
        var id: Keystroke { stroke }
    }

    private static let editing = [
        Key(title: "esc", name: "Escape", stroke: .escape), Key(title: "tab", name: "Tab", stroke: .tab),
    ]

    private static let moving = [
        Key(title: "left", name: "Left Arrow", stroke: .left, symbol: "arrow.left"),
        Key(title: "down", name: "Down Arrow", stroke: .down, symbol: "arrow.down"),
        Key(title: "up", name: "Up Arrow", stroke: .up, symbol: "arrow.up"),
        Key(title: "right", name: "Right Arrow", stroke: .right, symbol: "arrow.right"),
        Key(title: "shift tab", name: "Shift-Tab", stroke: .backTab, symbol: "arrow.left.to.line"),
        Key(title: "home", name: "Home", stroke: .home), Key(title: "end", name: "End", stroke: .end),
        Key(title: "pgup", name: "Page Up", stroke: .pageUp), Key(title: "pgdn", name: "Page Down", stroke: .pageDown),
        Key(title: "del", name: "Forward Delete", stroke: .forwardDelete),
    ]

    var body: some View {
        @Bindable var session = session
        HStack {
            Button("Hide Keyboard", systemImage: "keyboard.chevron.compact.down") {
                _ = session.view.resignFirstResponder()
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.glass)
            .accessibilityShowsLargeContentViewer {
                Label("Hide Keyboard", systemImage: "keyboard.chevron.compact.down")
            }
            ScrollView(.horizontal) {
                HStack {
                    ForEach(Self.editing) { key in button(key) }
                    modifier("ctrl", "Control", isOn: $session.hasControl)
                    modifier("alt", "Alt", isOn: $session.hasAlt)
                    ForEach(Self.moving) { key in button(key) }
                    ForEach(1...12, id: \.self) { number in
                        Button {
                            session.tap(.function(number))
                        } label: {
                            Text(verbatim: "F\(number)").accessibilityShowsLargeContentViewer()
                        }
                        .buttonStyle(.glass)
                    }
                }
            }
            .scrollIndicators(.hidden)
            .scrollClipDisabled()
            .disabled(session.model.phase != .open)
        }
        .controlSize(.large)
        // Keys of one row stay one row; the largest sizes have the large content viewer.
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
        .padding(.horizontal)
        .padding(.vertical, 6)
        .onReceive(reset(.terminalViewControlModifierReset)) { _ in session.hasControl = false }
        .onReceive(reset(.terminalViewMetaModifierReset)) { _ in session.hasAlt = false }
    }

    // A letter typed after one of them used it up.
    private func reset(_ name: Notification.Name) -> NotificationCenter.Publisher {
        NotificationCenter.default.publisher(for: name, object: session.view)
    }

    private func modifier(_ title: String, _ name: LocalizedStringResource, isOn: Binding<Bool>) -> some View {
        Toggle(isOn: isOn) {
            Text(verbatim: title)
                .accessibilityLabel(Text(name))
                .accessibilityShowsLargeContentViewer { Text(name) }
        }
        .toggleStyle(.button)
        .buttonStyle(.glass)
        .accessibilityHint("Goes with the next key")
    }

    private func button(_ key: Key) -> some View {
        Button {
            session.tap(key.stroke)
        } label: {
            Group {
                if let symbol = key.symbol { Image(systemName: symbol) } else { Text(verbatim: key.title) }
            }
            .accessibilityLabel(Text(key.name))
            .accessibilityShowsLargeContentViewer { Text(key.name) }
        }
        .buttonStyle(.glass)
        .buttonRepeatBehavior(.enabled)
    }
}
