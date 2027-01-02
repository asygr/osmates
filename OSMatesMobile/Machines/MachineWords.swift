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
        case .android: "Android"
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

extension MachineWhereabouts {
    var title: String {
        switch self {
        case .thisMac: String(localized: "On This Mac", comment: "Where a machine is")
        case .otherMac(let mac?): String(localized: "On \(mac)", comment: "Where a machine is: a Mac’s name")
        case .otherMac: String(localized: "On Another Mac", comment: "Where a machine is")
        case .moved(let mac?): String(localized: "Moved to \(mac)", comment: "A machine, and a Mac’s name")
        case .moved: String(localized: "Moved to Another Mac")
        case .parked: String(localized: "On No Mac", comment: "Where a machine is: only in its store")
        case .leaving: String(localized: "Leaving This Mac", comment: "A machine")
        case .arriving: String(localized: "Arriving", comment: "A machine")
        case .preparing: String(localized: "Preparing to Move", comment: "A machine")
        case .missing(let store?): String(localized: "Not in \(store) Any More", comment: "A machine and its store")
        case .missing: String(localized: "Not in Its Store Any More", comment: "A machine")
        case .other(let words): words
        }
    }
}

extension Choice {
    var title: String {
        switch kind {
        case .sharedWithMac: String(localized: "Shared With the Mac", comment: "A machine’s network")
        case .vpnCompatible: String(localized: "VPN Compatible", comment: "A machine’s network")
        case .hostOnlyNetwork: String(localized: "\(name), Without the Internet", comment: "A network’s name")
        case .everything: String(localized: "Everything", comment: "What of the internet a machine reaches")
        case .allowedSites: String(localized: "Allowed Sites", comment: "What of the internet a machine reaches")
        case .nothing: String(localized: "Nothing", comment: "What of the internet a machine reaches")
        case .network, .other: name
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
