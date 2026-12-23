import OSMatesMobilePresentation
import OSMatesScreenViewer
import UIKit

// Nobody sees it. It is a real text view because input methods such as Telex work on the text before the cursor.
final class KeyboardField: UITextView, UITextViewDelegate {
    // Whether it has the keyboard.
    var changed: (Bool) -> Void = { _ in }
    private let model: ScreenModel

    init(model: ScreenModel) {
        self.model = model
        super.init(frame: .zero, textContainer: nil)
        delegate = self
        autocorrectionType = .no
        autocapitalizationType = .none
        spellCheckingType = .no
        smartQuotesType = .no
        smartDashesType = .no
        smartInsertDeleteType = .no
        inlinePredictionType = .no
        writingToolsBehavior = .none
        alpha = 0.02
        isAccessibilityElement = false
        accessibilityElementsHidden = true
        inputAssistantItem.leadingBarButtonGroups = []
        inputAssistantItem.trailingBarButtonGroups = []
    }

    @available(*, unavailable) required init?(coder: NSCoder) { nil }

    override func becomeFirstResponder() -> Bool {
        let did = super.becomeFirstResponder()
        if did { changed(true) }
        return did
    }

    func textViewDidEndEditing(_ textView: UITextView) {
        model.viewer.letGo()
        empty()
        changed(false)
    }

    // An input method's unfinished letters stay here until it is done with them.
    func textViewDidChange(_ textView: UITextView) {
        guard markedTextRange == nil else { return }
        if model.fieldChanged(to: text) { empty() }
    }

    private func empty() {
        text = ""
        model.fieldWasEmptied()
    }

    override func deleteBackward() {
        if text.isEmpty { model.tap(KeyUsage.delete) } else { super.deleteBackward() }
    }

    // The cursor stays behind the last letter, where the machine's is.
    func textViewDidChangeSelection(_ textView: UITextView) {
        let end = (text as NSString).length
        if markedTextRange == nil, selectedRange != NSRange(location: end, length: 0) {
            selectedRange = NSRange(location: end, length: 0)
        }
    }

    // Copy, Paste and Select All are the machine's.
    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool { false }

    override var editingInteractionConfiguration: UIEditingInteractionConfiguration { .none }

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        if !HardwareKeys.take(presses, isDown: true, model) { super.pressesBegan(presses, with: event) }
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        if !HardwareKeys.take(presses, isDown: false, model) { super.pressesEnded(presses, with: event) }
    }

    override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        if !HardwareKeys.take(presses, isDown: false, model) { super.pressesCancelled(presses, with: event) }
    }
}

// A real keyboard's keys go as they are: the machine has a keyboard layout and input methods of its own.
@MainActor enum HardwareKeys {
    static func take(_ presses: Set<UIPress>, isDown: Bool, _ model: ScreenModel) -> Bool {
        guard model.isInControl else { return false }
        let keys = presses.compactMap { press in
            press.key.map { (UInt16(clamping: $0.keyCode.rawValue), press.timestamp) }
        }
        for (usage, time) in keys { model.viewer.key(usage, isDown: isDown, at: time) }
        return !keys.isEmpty
    }
}
