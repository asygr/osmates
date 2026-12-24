import Foundation
import OSMatesMobileDomain
import SwiftUI

extension MachineSummary {
    // Nil for an ordinary machine.
    var kind: String? {
        if isTemplate { return String(localized: "Template", comment: "A machine that others are made from") }
        return isTemporary
            ? String(localized: "Temporary", comment: "A machine that goes away when it stops") : nil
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
