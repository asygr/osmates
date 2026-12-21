import Foundation
import OSMatesDomain
import OSMatesPresentation
import SwiftUI

// The next steps of a roaming failure that Settings, Machine Settings and their sheets take themselves: a page, Account
// Settings…, Date & Time Settings…, Check for Updates…, which checks as the app menu's item does, and from Machine
// Settings, Roaming Settings… (ADR-0260 point 26).
@MainActor
enum RoamingRecovery {
    static let performed: Set<RecoveryAction.Kind> = [.openPage, .accountSettings, .openDateAndTime, .checkForUpdates]

    static func explanation(_ error: any Error, performing kinds: Set<RecoveryAction.Kind> = performed) -> Explanation {
        explanation(Explanation(error), performing: kinds)
    }

    static func explanation(_ explanation: Explanation, performing kinds: Set<RecoveryAction.Kind>) -> Explanation {
        var shown = explanation
        shown.actions = shown.actions.filter { kinds.contains($0.kind) }
        return shown
    }

    // A sheet closes before another pane of Settings shows under it.
    static func perform(
        _ action: RecoveryAction, openURL: OpenURLAction, settings: SettingsNavigation?, openWindow: OpenWindowAction,
        updater: SoftwareUpdater?, dismiss: DismissAction? = nil
    ) {
        switch action {
        case .openPage(let link): openURL(link.url)
        case .openDateAndTime:
            if let url = URL(string: "x-apple.systempreferences:com.apple.Date-Time-Settings.extension") {
                openURL(url)
            }
        case .accountSettings:
            dismiss?()
            SettingsNavigation.show(.account, in: settings, with: openWindow)
        case .checkForUpdates:
            updater?.checkForUpdates()
        case .roamingSettings:
            dismiss?()
            SettingsNavigation.show(.roaming, in: settings, with: openWindow)
        default: break
        }
    }
}
