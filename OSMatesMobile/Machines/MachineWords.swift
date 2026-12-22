import Foundation
import OSMatesMobileDomain
import SwiftUI

extension MachineSummary {
    // The Mac's words, which name what goes on too, or this app's for a Mac that sends none.
    var status: String {
        if let stateTitle, !stateTitle.isEmpty { return stateTitle }
        return switch state {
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
}

extension MachineSummary {
    // Nil for an ordinary machine.
    var kind: String? {
        if isTemplate { return String(localized: "Template", comment: "A machine that others are made from") }
        return isTemporary
            ? String(localized: "Temporary", comment: "A machine that goes away when it stops") : nil
    }
}

extension MachineState {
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

extension GuestSystem {
    var title: String? {
        switch self {
        case .linux: "Linux"
        case .macOS: "macOS"
        case .windows: "Windows"
        case .freeBSD: "FreeBSD"
        case .other: nil
        }
    }
}

extension MachineDetails.GuestAgent {
    var status: String {
        switch self {
        case .missing: String(localized: "Not Installed", comment: "OSMates Agent in a machine")
        case .starting: String(localized: "Starting")
        case .running: String(localized: "Running")
        case .outdated: String(localized: "Needs an Update", comment: "OSMates Agent in a machine")
        case .other(let word): word
        }
    }
}

enum Sizes {
    static func memory(_ bytes: Int64) -> String { bytes.formatted(.byteCount(style: .memory)) }
    static func disk(_ bytes: Int64) -> String { bytes.formatted(.byteCount(style: .file)) }
}

struct MachineStatusLabel: View {
    let machine: MachineSummary

    var body: some View {
        Label {
            Text(verbatim: machine.status)
        } icon: {
            Image(systemName: machine.state.symbol)
        }
        .labelStyle(TightLabelStyle())
    }
}

// In a list row the system gives a label's icon a column of its own, which is for the row's own icon.
struct TightLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            configuration.icon.accessibilityHidden(true)
            configuration.title
        }
    }
}
