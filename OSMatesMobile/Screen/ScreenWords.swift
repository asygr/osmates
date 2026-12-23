import OSMatesMobileDomain
import OSMatesMobilePresentation
import OSMatesScreenWire
import SwiftUI

extension ScreenModel {
    // Under the machine's name.
    var status: String {
        if cover == .machineGone || viewer.phase == .connecting || viewer.phase == .waiting { return "" }
        guard summary?.state.isOn == true else { return summary?.status ?? "" }
        if let agent, !agent.isPaused { return agent.status }
        if isInControl { return String(localized: "You’re in control") }
        return summary?.status ?? ""
    }
}

// The words over a picture or in its place.
struct CoverWords {
    var title: LocalizedStringResource
    var detail: String?
    var symbol: String?
}

@MainActor extension ScreenModel.Cover {
    func words(mac: String, isInControl: Bool) -> CoverWords {
        switch self {
        case .connecting: CoverWords(title: "Connecting…")
        case .reconnecting: CoverWords(title: "Reconnecting…")
        case .stalled: CoverWords(title: "Waiting for Your Mac…")
        case .noPicture(let reason): Self.words(for: reason, isInControl: isInControl)
        case .mac(let notice):
            CoverWords(title: "Can’t Show the Screen", detail: notice.text(mac: mac), symbol: notice.symbol)
        case .machineOff:
            CoverWords(
                title: "The Machine Isn’t Running",
                detail: String(localized: "Its screen shows here once it runs."), symbol: "power")
        case .machineGone:
            CoverWords(
                title: "Machine Not Found", detail: String(localized: "It isn’t on this Mac anymore."),
                symbol: "questionmark.square.dashed")
        case .tooManyViewers:
            CoverWords(
                title: "Too Many Viewers",
                detail: String(localized: "Close this machine’s screen on another device, then try again."),
                symbol: "person.2")
        case .ended:
            CoverWords(
                title: "The Screen Closed",
                detail: String(localized: "Your Mac and this \(Device.name) didn’t understand each other."),
                symbol: "exclamationmark.triangle")
        }
    }

    private static func words(for reason: NoPicture?, isInControl: Bool) -> CoverWords {
        switch reason {
        case .displayAsleep:
            CoverWords(
                title: "The Display Is Asleep",
                detail: isInControl ? String(localized: "Move the pointer or press a key to wake it.") : nil,
                symbol: "moon.zzz")
        case .locked, .loginWindow, .loginScreen, .nobodySignedIn:
            CoverWords(
                title: reason == .locked ? "The Machine Is Locked" : "Nobody Is Signed In",
                detail: String(localized: "Sign in to it on your Mac to see its screen here."), symbol: "lock")
        case .screenRecordingNotAllowed, .consentRefused:
            CoverWords(
                title: "Screen Sharing Isn’t Allowed",
                detail: String(localized: "Allow OSMates Agent to record the screen in the machine’s settings."),
                symbol: "eye.slash")
        case .consent:
            CoverWords(
                title: "The Machine Is Asking",
                detail: String(localized: "Allow screen sharing in the machine’s window on your Mac."),
                symbol: "hand.raised")
        case .waylandUnsupported, .unsupportedFormat, .displayTooLarge:
            CoverWords(
                title: "This Screen Can’t Be Shown",
                detail: String(localized: "Open the machine’s window on your Mac instead."), symbol: "display")
        case .noDisplay:
            CoverWords(
                title: "No Display", detail: String(localized: "This machine has no screen."), symbol: "display")
        case .agentNotUp:
            CoverWords(
                title: "Starting",
                detail: String(localized: "The screen shows once OSMates Agent runs in the machine."),
                symbol: "clock")
        case .agentTooOld:
            CoverWords(
                title: "OSMates Agent Needs an Update",
                detail: String(localized: "Update it in the machine’s window on your Mac."), symbol: "arrow.down.circle"
            )
        case .captureSuspended, .captureFailed, .encoderUnavailable, nil:
            CoverWords(
                title: "No Picture Right Now", detail: String(localized: "It comes back by itself."), symbol: "display")
        }
    }
}

@MainActor extension ScreenModel.Notice {
    var text: String {
        switch self {
        case .controlEnded(let agent?): String(localized: "\(agent) is using the machine again")
        case .controlEnded(agent: nil): String(localized: "You’re not in control anymore")
        case .inputLost: String(localized: "Your last input may not have reached the machine")
        case .copied: String(localized: "Copied from the machine")
        case .pasted: String(localized: "On the machine’s clipboard. Paste it there.")
        case .failed(.refused(let problem)): problem.title
        case .failed: String(localized: "Your Mac didn’t answer")
        }
    }

    var symbol: String {
        switch self {
        case .controlEnded: "hand.raised"
        case .inputLost, .failed: "exclamationmark.triangle"
        case .copied, .pasted: "doc.on.clipboard"
        }
    }
}

extension TouchMode {
    var title: LocalizedStringResource {
        switch self {
        case .trackpad: "Trackpad"
        case .direct: "Direct Touch"
        }
    }

    var explanation: LocalizedStringResource {
        switch self {
        case .trackpad: "Your finger moves the pointer. Tap to click, tap with two fingers to right-click."
        case .direct: "You click where you tap. Tap with two fingers or touch and hold to right-click."
        }
    }

    // On the button that turns the other one on.
    var switchTitle: LocalizedStringResource {
        switch self {
        case .trackpad: "Use Direct Touch"
        case .direct: "Use as Trackpad"
        }
    }

    var symbol: String {
        switch self {
        case .trackpad: "cursorarrow"
        case .direct: "hand.point.up.left"
        }
    }

    var other: TouchMode { self == .trackpad ? .direct : .trackpad }
}
