import AppKit
import OSMatesDomain
import OSMatesInterface
import OSMatesPresentation
import SwiftUI

// A system panel over the app in front, which stays active. Closing it answers nothing.
@MainActor
final class AgentQuestionPanel: NSObject, NSWindowDelegate {
    private let questions: AgentQuestions
    private var known: Set<WaitingQuestion.ID> = []
    private var panel: NSPanel?
    private var shown: WaitingQuestion?

    init(questions: AgentQuestions) {
        self.questions = questions
        super.init()
        questions.present = { [weak self] in self?.show(takingKeyboard: true) }
    }

    func follow() {
        Task { [weak self, questions] in
            for await waiting in Observations({ questions.all }) {
                self?.take(waiting)
            }
        }
    }

    func show(takingKeyboard: Bool = false) {
        guard let current = questions.current else { return }
        let panel = panel ?? makePanel()
        fill(panel, with: current)
        panel.orderFrontRegardless()
        if takingKeyboard {
            panel.makeKey()
        }
    }

    // The panel stays closed over the questions the person closed it on, and comes back for a new one.
    private func take(_ waiting: [WaitingQuestion]) {
        let new = waiting.first { !known.contains($0.id) }
        known = Set(waiting.map(\.id))
        guard !waiting.isEmpty else {
            panel?.close()
            return
        }
        if let panel, let current = questions.current {
            fill(panel, with: current)
        } else if let new {
            questions.bringFirst(new.id)
            show()
        }
    }

    private func fill(_ panel: NSPanel, with question: WaitingQuestion) {
        guard question != shown, let content = panel.contentView as? QuestionHost else { return }
        let isNext = question.id != shown?.id
        shown = question
        content.rootView = AgentQuestionView(question, questions: questions)
        panel.title = question.question.title(in: .app)
        guard isNext else { return }
        if !panel.isVisible {
            place(panel, sized: content.fittingSize)
        }
        NSAccessibility.post(
            element: panel, notification: .announcementRequested,
            userInfo: [
                .announcement: AgentWords.spoken(question),
                .priority: NSAccessibilityPriorityLevel.high.rawValue,
            ])
    }

    private func place(_ panel: NSPanel, sized size: NSSize) {
        panel.setContentSize(size)
        if let area = NSScreen.main?.visibleFrame {
            panel.setFrameOrigin(area.origin)
        }
        panel.center()
    }

    private func makePanel() -> NSPanel {
        let panel = NSPanel(
            contentRect: .zero, styleMask: [.titled, .closable, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.contentView = QuestionHost(rootView: nil)
        panel.identifier = NSUserInterfaceItemIdentifier("agent-question")
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.isMovableByWindowBackground = true
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.canHide = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        for button in [NSWindow.ButtonType.miniaturizeButton, .zoomButton] {
            panel.standardWindowButton(button)?.isHidden = true
        }
        panel.delegate = self
        self.panel = panel
        return panel
    }

    func windowWillClose(_ notification: Notification) {
        questions.disappeared()
        panel?.contentView = nil
        panel = nil
        shown = nil
    }
}

// The app is not active, so the first click would only give the panel the keyboard.
private final class QuestionHost: NSHostingView<AgentQuestionView?> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}
