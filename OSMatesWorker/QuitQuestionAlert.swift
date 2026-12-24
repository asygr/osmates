import AppKit
import OSMatesApplication
import OSMatesDomain
import OSMatesInterface
import OSMatesPresentation

// The question a worker's Quit asks, also while it waits for a guest, or the note that it failed: a sheet on the
// machine's window, or an app-modal alert for a machine without one (ADR-0091).
final class QuitQuestionAlert {
    enum Answer {
        case end(QuitWay)
        case keepWaiting
        case cancel
    }

    private let alert = NSAlert()
    private let answers: [Answer]
    private var completion: ((Answer, _ remembers: Bool) -> Void)?
    private weak var window: NSWindow?

    // Cancel is never the default. A machine that cannot suspend offers no default button and no checkbox, so that no
    // choice for the machines that can is made from it.
    init(_ question: QuitQuestion, machine: String, memory: UInt64, traits: MachineTraits, hasWindow: Bool) {
        alert.messageText = MachineText.quitTitle(question, machine: machine)
        alert.informativeText = MachineText.quitText(question, memory: memory, traits: traits, hasWindow: hasWindow)
        switch question {
        case .suspendOrShutDown:
            alert.alertStyle = .informational
            alert.addButton(withTitle: MachineAction.suspend.title)
            answers = [.end(.suspend), .end(.shutDown), .cancel]
            alert.showsSuppressionButton = true
            // AppKit's title follows the Mac's language and its identifier is its own.
            alert.suppressionButton?.setAccessibilityIdentifier("quit.doNotAskAgain")
        case .shutDown:
            alert.alertStyle = .informational
            answers = [.end(.shutDown), .cancel]
        case .forceStop:
            // Only the critical style looks different from the others: a caution badge, for a loss the person did not
            // ask for.
            alert.alertStyle = .critical
            answers = [.end(.forceStop), .cancel]
        }
        if case .forceStop = question {
            addForceStop(machine)
        } else {
            addDestructive(MachineAction.shutDown.title)
        }
        addCancel()
        letsMacOSQuit()
    }

    // The guest was asked to shut down and the machine is still on. Return waits on, which loses nothing.
    init(
        waitingFor machine: String, _ warning: StopPolicy.ForceStopWarning, didNotShutDown: Bool,
        because obstacle: ShutDownObstacle?
    ) {
        alert.messageText = MachineText.stillOnTitle(machine: machine, didNotShutDown: didNotShutDown)
        alert.informativeText = MachineText.stillOnText(warning, because: obstacle)
        alert.addButton(withTitle: String(localized: "Keep Waiting"))
        answers = [.keepWaiting, .end(.forceStop), .cancel]
        addForceStop(machine)
        addCancel()
        letsMacOSQuit()
    }

    // Not the menu item's title, whose "…" says that a question follows.
    private func addForceStop(_ machine: String) {
        addDestructive(ConfirmationWords.forceStop(machine: machine, warning: .powerCut).action)
    }

    private func addDestructive(_ title: String) {
        let button = alert.addButton(withTitle: title)
        button.hasDestructiveAction = true
        button.keyEquivalent = ""
    }

    private func addCancel() {
        alert.addButton(withTitle: String(localized: "Cancel")).keyEquivalent = "\u{1b}"
    }

    // A quit the person chose that failed, with OK alone.
    init(failure title: String, _ text: String) {
        alert.messageText = title
        alert.informativeText = text
        answers = [.cancel]
        letsMacOSQuit()
    }

    // Otherwise AppKit refuses every quit while the alert shows, a logout's too, without asking the delegate.
    private func letsMacOSQuit() {
        alert.window.preventsApplicationTerminationWhenModal = false
    }

    func begin(on window: NSWindow?, completion: @escaping (Answer, _ remembers: Bool) -> Void) {
        self.completion = completion
        guard let window else {
            // A modal loop begun in a main-queue block holds the main actor, and the machine's reports with it.
            RunLoop.main.perform(inModes: [.default]) { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, self.completion != nil else { return }
                    self.finish(self.alert.runModal())
                }
            }
            return
        }
        self.window = window
        alert.beginSheetModal(for: window) { [weak self] response in self?.finish(response) }
    }

    // The machine ended, the worker ends or macOS's quit took over: the alert goes unanswered.
    func close() {
        completion = nil
        if let window {
            window.endSheet(alert.window)
        } else if NSApp.modalWindow === alert.window {
            NSApp.stopModal(withCode: .abort)
        }
    }

    func bringForward() {
        if window == nil {
            alert.window.orderFront(nil)
        }
    }

    private func finish(_ response: NSApplication.ModalResponse) {
        guard let completion else { return }
        self.completion = nil
        let index = response.rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
        let answer = answers.indices.contains(index) ? answers[index] : .cancel
        completion(answer, alert.suppressionButton?.state == .on)
    }
}
