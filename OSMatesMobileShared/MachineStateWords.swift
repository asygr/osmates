import Foundation
import OSMatesMobileDomain

extension MachineSummary {
    // The Mac's words, which name what goes on too, or this app's for a Mac that sends none.
    var status: String {
        if let stateTitle, !stateTitle.isEmpty { return stateTitle }
        return state.title
    }
}

extension MachineState {
    var title: String {
        switch self {
        case .starting: String(localized: "Starting")
        case .waitingToStart: String(localized: "Waiting to Start")
        case .running: String(localized: "Running")
        case .paused: String(localized: "Paused")
        case .stopping: String(localized: "Shutting Down")
        case .off: String(localized: "Off", comment: "The state of a machine")
        case .failed: String(localized: "Failed")
        case .suspended: String(localized: "Suspended")
        case .offline: String(localized: "Offline")
        case .other(let word): word
        }
    }

    // As in the Mac app.
    var symbol: String {
        switch self {
        case .waitingToStart, .starting: "clock"
        case .running: "play.circle"
        case .paused: "pause.circle"
        case .stopping: "power"
        case .off: "stop.circle"
        case .failed: "exclamationmark.triangle"
        case .suspended: "moon.zzz"
        case .offline: "externaldrive.badge.xmark"
        case .other: "questionmark.circle"
        }
    }
}

extension AgentHold {
    var status: String {
        isPaused
            ? String(localized: "\(name) is paused", comment: "An agent, while a person uses its machine")
            : String(localized: "\(name) is using it", comment: "An agent and a machine")
    }
}
