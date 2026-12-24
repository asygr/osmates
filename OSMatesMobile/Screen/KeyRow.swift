import OSMatesMobileDomain
import OSMatesMobilePresentation
import OSMatesScreenViewer
import SwiftUI

// The keys a machine needs and the keyboard on screen lacks.
struct KeyRow: View {
    let controls: ScreenControls

    private struct Key: Identifiable {
        var title: String
        var name: LocalizedStringResource
        var usage: UInt16
        var symbol: String?
        var id: UInt16 { usage }
    }

    private var isMac: Bool { controls.model.system == .macOS }

    private var modifiers: [Key] {
        [
            Key(title: "ctrl", name: "Control", usage: KeyUsage.control),
            Key(title: "shift", name: "Shift", usage: KeyUsage.shift, symbol: "shift"),
            isMac
                ? Key(title: "opt", name: "Option", usage: KeyUsage.option, symbol: "option")
                : Key(title: "alt", name: "Alt", usage: KeyUsage.option),
            isMac
                ? Key(title: "cmd", name: "Command", usage: KeyUsage.command, symbol: "command")
                : controls.model.system == .windows
                    ? Key(title: "win", name: "Windows Key", usage: KeyUsage.command)
                    : Key(title: "super", name: "Super", usage: KeyUsage.command),
        ]
    }

    private static let editing = [
        Key(title: "esc", name: "Escape", usage: KeyUsage.escape),
        Key(title: "tab", name: "Tab", usage: KeyUsage.tab),
    ]

    private static let moving = [
        Key(title: "left", name: "Left Arrow", usage: KeyUsage.left, symbol: "arrow.left"),
        Key(title: "down", name: "Down Arrow", usage: KeyUsage.down, symbol: "arrow.down"),
        Key(title: "up", name: "Up Arrow", usage: KeyUsage.up, symbol: "arrow.up"),
        Key(title: "right", name: "Right Arrow", usage: KeyUsage.right, symbol: "arrow.right"),
        Key(title: "home", name: "Home", usage: KeyUsage.home),
        Key(title: "end", name: "End", usage: KeyUsage.end),
        Key(title: "pgup", name: "Page Up", usage: KeyUsage.pageUp),
        Key(title: "pgdn", name: "Page Down", usage: KeyUsage.pageDown),
        Key(title: "del", name: "Forward Delete", usage: KeyUsage.forwardDelete),
    ]

    var body: some View {
        HStack {
            Button("Hide Keyboard", systemImage: "keyboard.chevron.compact.down") { controls.isTyping = false }
                .labelStyle(.iconOnly)
                .buttonStyle(.glass)
                .accessibilityShowsLargeContentViewer {
                    Label("Hide Keyboard", systemImage: "keyboard.chevron.compact.down")
                }
            ScrollView(.horizontal) {
                HStack {
                    ForEach(Self.editing) { key in button(key) }
                    ForEach(modifiers) { key in
                        Toggle(isOn: isArmed(key.usage)) { label(key) }
                            .toggleStyle(.button)
                            .buttonStyle(.glass)
                            .accessibilityHint("Goes with the next key")
                    }
                    ForEach(Self.moving) { key in button(key) }
                    ForEach(1...12, id: \.self) { number in
                        Button {
                            controls.model.tap(KeyUsage.function(number))
                        } label: {
                            Text(verbatim: "F\(number)").accessibilityShowsLargeContentViewer()
                        }
                        .buttonStyle(.glass)
                    }
                }
            }
            .scrollIndicators(.hidden)
            .scrollClipDisabled()
            .disabled(!controls.model.takesInput)
        }
        .controlSize(.large)
        // Keys of one row stay one row; the largest sizes have the large content viewer.
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
        .padding(.horizontal)
        .padding(.vertical, 6)
    }

    private func button(_ key: Key) -> some View {
        Button {
            controls.model.tap(key.usage)
        } label: {
            label(key)
        }
        .buttonStyle(.glass)
        .buttonRepeatBehavior(.enabled)
    }

    @ViewBuilder private func label(_ key: Key) -> some View {
        Group {
            if let symbol = key.symbol { Image(systemName: symbol) } else { Text(verbatim: key.title) }
        }
        .accessibilityLabel(Text(key.name))
        .accessibilityShowsLargeContentViewer { Text(key.name) }
    }

    private func isArmed(_ usage: UInt16) -> Binding<Bool> {
        Binding {
            controls.model.modifiers.contains(usage)
        } set: { _ in
            controls.model.toggle(usage)
        }
    }
}
