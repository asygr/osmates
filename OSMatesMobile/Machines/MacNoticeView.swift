import OSMatesMobileDomain
import OSMatesMobilePresentation
import SwiftUI
import UIKit

@MainActor extension MacNotice {
    // In a sentence of a list's row. `mac` is the name the person gave the Mac.
    func text(mac: String) -> String {
        switch self {
        case .noNetwork: String(localized: "This \(Device.name) isn’t connected to a network.")
        case .localNetworkOff: String(localized: "Turn on Local Network for OSMates in Settings to reach this Mac.")
        case .vpnNeeded: String(localized: "Turn on your VPN to reach this Mac.")
        case .unreachable:
            String(localized: "Can’t reach this Mac. Check that it’s awake and on the same network.")
        case .otherComputer: String(localized: "Another computer answers at this Mac’s address.")
        case .removed: String(localized: "“\(mac)” removed this \(Device.name).")
        case .maybeRemoved:
            String(localized: "This Mac ends every connection. It may have removed this \(Device.name).")
        case .updateMac: String(localized: "Update OSMates on this Mac to use it here.")
        case .updateApp: String(localized: "Update OSMates on this \(Device.name) to use this Mac.")
        case .keysGone:
            String(
                localized:
                    "The keys this \(Device.name) uses with your Macs are gone. Remove your Macs, then add them again."
            )
        case .keysUnavailable: String(localized: "OSMates can’t use its keys on this \(Device.name) now.")
        case .refused(let problem): [problem.title, problem.detail].compactMap(\.self).joined(separator: " ")
        }
    }

    var symbol: String {
        switch self {
        case .noNetwork: "wifi.slash"
        case .localNetworkOff: "network.slash"
        case .vpnNeeded: "network.badge.shield.half.filled"
        case .unreachable, .otherComputer: "wifi.exclamationmark"
        case .removed, .maybeRemoved: "minus.circle"
        case .updateMac, .updateApp: "arrow.down.circle"
        case .keysGone, .keysUnavailable: "key.slash"
        case .refused: "exclamationmark.circle"
        }
    }
}

enum Device {
    // A product's name, the same in every language.
    static var name: String { UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "iPhone" }
}

extension MacSection {
    var lastUpdatedText: String? {
        staleSince.map { since in
            let moment: Date.FormatStyle =
                Calendar.current.isDateInToday(since)
                ? .dateTime.hour().minute() : .dateTime.month().day().hour().minute()
            return String(localized: "Last updated \(since.formatted(moment))")
        }
    }

    // A notice says it itself.
    var connectingText: String? { notice == nil ? lastUpdatedText : nil }
}

// Why a Mac can't be used, and the one thing to do about it.
struct MacNoticeView: View {
    let notice: MacNotice
    let section: MacSection
    @Environment(AppModel.self) private var app
    @Environment(Navigation.self) private var navigation
    @Environment(\.openURL) private var openURL
    @Environment(\.dynamicTypeSize) private var textSize

    var body: some View {
        VStack(alignment: .leading) {
            Label {
                VStack(alignment: .leading) {
                    Text(verbatim: notice.text(mac: section.name))
                    if !textSize.isAccessibilitySize { lastUpdated }
                }
            } icon: {
                Image(systemName: notice.symbol).foregroundStyle(.secondary)
            }
            // A label's text runs under its icon at these sizes, and only its first line is indented.
            if textSize.isAccessibilitySize { lastUpdated }
        }
        // A sidebar's list shows a button as plain text.
        button.foregroundStyle(.tint)
    }

    @ViewBuilder private var lastUpdated: some View {
        if let text = section.lastUpdatedText {
            Text(verbatim: text)
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var button: some View {
        switch notice.action {
        case .tryAgain:
            Button("Try Again") { Task { await app.library.retry(section.id) } }
                .disabled(section.isConnecting)
        case .addAgain: Button("Add This Mac Again…") { navigation.adding = app.addMac() }
        case .openSettings: Button("Open Settings") { openSettings() }
        case .manageMacs:
            Button("Manage Macs") {
                navigation[pagesOf: .settings] = []
                navigation.tab = .settings
            }
        }
    }

    private func openSettings() {
        if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
    }
}
