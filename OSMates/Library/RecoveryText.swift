import Foundation
import OSMatesDomain
import OSMatesInterface
import OSMatesPresentation
import SwiftUI

// The library's button for each action it performs, in the shared words (ADR-0104, ADR-0047 point 2).
enum RecoveryText {
    static func title(of action: RecoveryAction, needsFile: Bool = false) -> String {
        action.title(needsFile: needsFile)
    }

    static func identifier(of action: RecoveryAction) -> String {
        switch action {
        case .start(_, true, _): "library.startWithoutNetwork"
        case .start(_, _, true): "library.waitToStart"
        default: "library.action.\(action.kind.rawValue)"
        }
    }
}

// A failure's action from the library's alert or a detail: a destructive one asks first, a page opens in the browser,
// Account Settings… opens Settings > Account (ADR-0164 point 18), Insert Disc… the Open panel of the Discs section
// (ADR-0204), and Use Recovery Key… the library's sheet (ADR-0260 point 16).
@MainActor
enum LibraryActions {
    // On the machine `id` whatever its name is now, else on the one the action names.
    static func perform(
        _ action: RecoveryAction, for failure: LibraryModel.Failure? = nil, on id: VirtualMachineID? = nil,
        in model: LibraryModel, openURL: OpenURLAction, settings: SettingsNavigation, openWindow: OpenWindowAction
    ) {
        let item = id.map(model.item) ?? action.machineName.flatMap { name in model.items.first { $0.name == name } }
        switch action {
        case .accountSettings:
            settings.show(.account, with: openWindow)
        case .roamingSettings:
            settings.show(.roaming, with: openWindow)
        case .checkForUpdates:
            OSMatesApp.updater.checkForUpdates()
        case .delete:
            guard let item else { return }
            Task { await Confirmation.delete(item, in: model) }
        case .startFromDisk(_, let inRecovery):
            guard let item else { return }
            Task { await Confirmation.startFromDisk(item, inRecovery: inRecovery, in: model) }
        case .authorize(_, .newTPM):
            guard let item else { return }
            Task { await Confirmation.newTPM(item, in: model) }
        case .moveHere:
            guard let item else { return }
            Task { await model.moveHere(item) { await Confirmation.forcedMove($0) } }
        case .insertDisc:
            guard let item else { return }
            DiscPanel.choose(for: item.name, changing: item.disc != nil) { file in
                Task { await model.insertDisc(file, into: item) }
            }
        default:
            Task {
                let url =
                    if let id { await model.perform(action, onMachine: id) } else {
                        await model.perform(action, for: failure)
                    }
                if let url {
                    openURL(url)
                }
            }
        }
    }
}
