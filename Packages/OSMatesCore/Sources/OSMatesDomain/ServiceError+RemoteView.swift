import Foundation

// A view's reasons, worded once for the remote window, the command line and the trail. The remote window offers its
// own buttons beside them, Sign In among them, since a recovery action here would run on the viewing Mac (ADR-0174).
extension ServiceError {
    static func remoteView(_ machine: String, _ reason: RemoteViewReason, in words: Wording) -> Explanation {
        var explanation = remoteViewWords(machine, reason, in: words)
        explanation.kind =
            reason.isTemporary ? .temporary : reason == .noDisplay || reason == .displayTooLarge ? .wrongInput : .failed
        return explanation
    }

    private static func remoteViewWords(_ machine: String, _ reason: RemoteViewReason, in words: Wording) -> Explanation
    {
        switch reason {
        case .notRunning:
            words.explanation(
                problem: "\(machine) isn't running, so there's nothing to view.",
                suggestion: "Start it, then open it again.")
        case .noDisplay:
            words.explanation(
                problem: "\(machine) has no display, so there's nothing to view.",
                suggestion: "Give it a display in its settings, or reach it over SSH.")
        case .tooManyViews:
            words.explanation(
                problem: "\(machine) is viewed from 2 places already, the most it takes.",
                suggestion: "Close one of those views, then open it again.")
        case .agentNotUp:
            words.explanation(
                problem: "\(machine) shows its screen once its guest agent answers.",
                suggestion: "Wait for it to start. A machine without the agent can be viewed only on its own Mac.")
        case .agentTooOld:
            words.explanation(
                problem: "\(machine)'s guest agent is too old to send its screen.",
                suggestion: "Wait a moment while it updates itself.")
        case .encoderUnavailable:
            words.explanation(
                problem: "The Mac \(machine) runs on couldn't start a video encoder for this view.",
                suggestion: "Open the view again. If it still fails, restart that Mac.")
        case .displayAsleep:
            words.explanation(
                problem: "\(machine)'s display is asleep.", suggestion: "Click or press a key in the view to wake it.")
        case .captureSuspended:
            words.explanation(
                problem: "macOS in \(machine) stopped sending its screen for now.",
                suggestion: "It comes back by itself; if it doesn't, open the machine's window on its own Mac.")
        case .screenRecordingNotAllowed:
            words.explanation(
                problem: "OSMates Agent in \(machine) isn't allowed to record the screen.",
                suggestion: """
                    In the machine's window on its own Mac, allow OSMates Agent in System Settings > Privacy & \
                    Security > Screen & System Audio Recording. Clones of the machine keep it.
                    """)
        case .loginWindow:
            words.explanation(
                problem: "\(machine) is at its login window. OSMates Agent sends the screen once someone signs in.",
                suggestion: "Sign in to view it.")
        case .locked:
            words.explanation(
                problem: "\(machine)'s screen is locked, and nothing behind the lock is sent.",
                suggestion: "Sign in to view it.")
        case .loginScreen:
            words.explanation(
                problem: "\(machine) shows its login screen, which isn't sent.",
                suggestion: "Restart it to sign in again.")
        case .nobodySignedIn:
            words.explanation(
                problem: "Nobody is signed in to \(machine) yet.", suggestion: "It signs in by itself in a moment.")
        case .consent:
            words.explanation(
                problem: "\(machine) asks on its own screen whether OSMates Agent may share it.",
                suggestion: "Allow it once in the machine's window on its own Mac, with the option to remember it on.")
        case .consentRefused:
            words.explanation(
                problem: "Sharing \(machine)'s screen was declined or stopped in the guest.",
                suggestion: "Open the view again to ask again.")
        case .unsupportedFormat:
            words.explanation(
                problem: "\(machine)'s screen uses a pixel format OSMates can't send.",
                suggestion: "Use a 32-bit color mode in the guest.")
        case .displayTooLarge:
            words.explanation(
                problem: "\(machine)'s display is too large to view from another Mac.",
                suggestion: "Set it to at most 16.7 million pixels, such as 5120 x 3200.")
        case .captureFailed:
            words.explanation(
                problem: "\(machine) stopped sending its screen.", suggestion: "It starts again by itself in a moment.")
        case .waylandUnsupported:
            words.explanation(
                problem: "\(machine) runs a Wayland desktop without a screen sharing portal OSMates can use.",
                suggestion: """
                    Install xdg-desktop-portal with the desktop's back end in the guest, such as \
                    xdg-desktop-portal-gnome or xdg-desktop-portal-kde, or view it in its window on its own Mac.
                    """)
        }
    }
}
