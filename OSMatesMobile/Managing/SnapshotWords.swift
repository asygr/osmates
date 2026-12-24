import Foundation
import OSMatesMobileDomain

extension MachineSnapshot {
    // The name somebody gave it, or what it was taken for.
    var shownTitle: String { occasion?.words ?? title }
}

extension MachineSnapshot.Occasion {
    fileprivate var words: String? {
        switch (kind, subject) {
        case (.beforeAgentSession, let agent?): String(localized: "Before \(agent)’s Session", comment: "A snapshot")
        case (.beforeUndoingSession, let agent?):
            String(localized: "Before Undoing \(agent)’s Session", comment: "A snapshot")
        case (.beforeReverting, let target?):
            String(localized: "Before Reverting to “\(target)”", comment: "A snapshot, and another one’s name")
        case (.beforeProgramReverted, let target?):
            String(
                localized: "Before a Program in the Machine Reverted to “\(target)”",
                comment: "A snapshot, and another one’s name")
        case (.hourly, _): String(localized: "Hourly Snapshot")
        case (.daily, _): String(localized: "Daily Snapshot")
        case (.scheduled, _): String(localized: "Scheduled Snapshot")
        case (.beforeOSMatesUpdate, let version?):
            String(localized: "Before OSMates \(version)", comment: "A snapshot, and the version of an update")
        case (.beforeMacOSUpdate, let version?):
            String(localized: "Before macOS \(version)", comment: "A snapshot, and the version of an update")
        case (.beforeMacOSUpdate, nil): String(localized: "Before a macOS Update", comment: "A snapshot")
        case (.beforeWindowsDrivers, let set?):
            String(localized: "Before Windows Drivers \(set)", comment: "A snapshot, and the drivers’ version")
        case (.beforeFirmwareUpdate, let version?):
            String(localized: "Before Firmware \(version)", comment: "A snapshot, and the version of an update")
        case (.askedByAccount, let account?):
            String(localized: "Asked For by \(account)", comment: "A snapshot, and an account in the machine")
        case (.checkpoint, let number?): String(localized: "Checkpoint \(number)", comment: "A snapshot")
        case (.receivedCheckpoint, let number?):
            String(localized: "Checkpoint \(number), Received", comment: "A snapshot from another Mac")
        default: nil
        }
    }
}
