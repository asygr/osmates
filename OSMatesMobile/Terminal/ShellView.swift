import OSMatesMobileDomain
import OSMatesMobilePresentation
import SwiftTerm
import SwiftUI

final class ShellView: TerminalView {
    weak var session: TerminalSession?
    private var spoken: Task<Void, Never>?
    private var lineCount = 0

    init() {
        super.init(frame: CGRect(x: 0, y: 0, width: 320, height: 480), font: Self.scaledFont)
        // The page has a row of its own.
        inputAccessoryView = nil
        inputAssistantItem.leadingBarButtonGroups = []
        inputAssistantItem.trailingBarButtonGroups = []
        accessibilityLabel = String(localized: "Terminal")
        applyColors()
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (view: Self, _) in
            view.font = Self.scaledFont
        }
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: Self, _) in view.applyColors() }
    }

    @available(*, unavailable) required init?(coder: NSCoder) { nil }

    // Past this a phone's line has too few letters for any program.
    private static var scaledFont: UIFont {
        UIFontMetrics(forTextStyle: .footnote).scaledFont(
            for: .monospacedSystemFont(ofSize: 13, weight: .regular), maximumPointSize: 28)
    }

    // The view keeps colors as they are now, not as they are named.
    private func applyColors() {
        nativeForegroundColor = .label.resolvedColor(with: traitCollection)
        nativeBackgroundColor = .systemBackground.resolvedColor(with: traitCollection)
        caretColor = .tintColor.resolvedColor(with: traitCollection)
        installColors(traitCollection.userInterfaceStyle == .dark ? Self.dark : Self.light)
    }

    // The sixteen a program names by number. Each is legible on its background, the light ones on white too.
    private static let dark = palette([
        0x5C5C61, 0xFF6961, 0x4CD964, 0xE5C04B, 0x6CB2FF, 0xDA8FFF, 0x70D7E0, 0xD1D1D6,
        0x8E8E93, 0xFF8A84, 0x7EE08F, 0xFFD968, 0x94C8FF, 0xE6B3FF, 0x9CE8EE, 0xFFFFFF,
    ])
    private static let light = palette([
        0x000000, 0xB3261E, 0x1B7A34, 0x7A5B00, 0x0B57D0, 0x8E24AA, 0x00697A, 0x6B6B70,
        0x55555A, 0xC5221F, 0x23803C, 0x8A6500, 0x1A66DB, 0x9C36B5, 0x007387, 0x6E6E73,
    ])

    private static func palette(_ colors: [UInt32]) -> [SwiftTerm.Color] {
        colors.map { color in
            func part(_ shift: UInt32) -> UInt16 { UInt16(color >> shift & 0xFF) * 257 }
            return SwiftTerm.Color(red: part(16), green: part(8), blue: part(0))
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard window != nil, bounds.width > 0, bounds.height > 0 else { return }
        session?.model.fit(TerminalSize(columns: getTerminal().cols, rows: getTerminal().rows))
    }

    override func becomeFirstResponder() -> Bool {
        let did = super.becomeFirstResponder()
        if did { session?.isTyping = true }
        return did
    }

    override func resignFirstResponder() -> Bool {
        let did = super.resignFirstResponder()
        if did { session?.isTyping = false }
        return did
    }

    override func paste(_ sender: Any?) {
        guard let text = UIPasteboard.general.string else { return }
        session?.model.write(PastedText(text).bytes(isBracketed: getTerminal().bracketedPasteMode))
    }

    // It stays on this device: a machine's output can hold a password.
    override func copy(_ sender: Any?) {
        guard let text = getSelection(), !text.isEmpty else { return }
        UIPasteboard.general.setItems([[UIPasteboard.typeAutomatic: text]], options: [.localOnly: true])
        clearSelection()
    }

    func show(_ data: Data) {
        feed(byteArray: ArraySlice(data))
        if UIAccessibility.isVoiceOverRunning { speak(data) }
    }

    // The new lines, once the output rests.
    private func speak(_ data: Data) {
        lineCount += data.count { $0 == 0x0A }
        spoken?.cancel()
        spoken = Task {
            guard (try? await Task.sleep(for: .milliseconds(400))) != nil else { return }
            let terminal = getTerminal()
            let last = terminal.getCursorLocation().y
            let text = (max(0, last - lineCount)...max(0, last))
                .compactMap { terminal.getLine(row: $0)?.translateToString(trimRight: true) }
                .filter { !$0.isEmpty }.joined(separator: "\n")
            lineCount = 0
            if !text.isEmpty { UIAccessibility.post(notification: .announcement, argument: text) }
        }
    }
}

// The view belongs to its session. A page of another width takes it from the one before.
struct TerminalCanvas: UIViewRepresentable {
    let view: ShellView
    // From VoiceOver, which SwiftUI's own modifier doesn't do for a UIKit view.
    let isHidden: Bool

    func makeUIView(context: Context) -> UIView {
        let holder = UIView()
        view.frame = holder.bounds
        view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        holder.addSubview(view)
        return holder
    }

    func updateUIView(_ holder: UIView, context: Context) { holder.accessibilityElementsHidden = isHidden }
}
