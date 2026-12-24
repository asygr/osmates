import Foundation
import OSMatesMobileDomain
import OSMatesMobilePresentation
import SwiftUI

extension MachineAction {
    // With an ellipsis where a question or a sheet comes first.
    var title: String {
        switch kind {
        case .start: String(localized: "Start", comment: "A machine")
        case .suspend: String(localized: "Suspend")
        case .resume: String(localized: "Resume")
        case .restart: String(localized: "Restart")
        case .shutDown: String(localized: "Shut Down")
        case .endSession: String(localized: "End Agent Session")
        case .startFromDisk:
            needsConfirmation ? String(localized: "Start From Disk…") : String(localized: "Start From Disk")
        case .forceStop: needsConfirmation ? String(localized: "Force Stop…") : String(localized: "Force Stop")
        case .undoSession:
            needsConfirmation
                ? String(localized: "Undo Agent Session…") : String(localized: "Undo Agent Session")
        case .delete: needsConfirmation ? String(localized: "Delete Machine…") : String(localized: "Delete Machine")
        case .deleteSnapshot: needsConfirmation ? String(localized: "Delete…") : String(localized: "Delete")
        case .revert: needsConfirmation ? String(localized: "Revert…") : String(localized: "Revert")
        case .clone: String(localized: "Clone…")
        case .rename: String(localized: "Rename…")
        case .takeSnapshot, .takeSnapshotWithoutMemory: String(localized: "Take Snapshot…")
        case .growDisk: String(localized: "Make Disk Larger…")
        case .changeSettings, .changeNetwork: String(localized: "Settings")
        case .openTerminal: String(localized: "Terminal")
        case .acceptHostKeys: String(localized: "Accept New Keys")
        case .sendFiles: String(localized: "Send Files")
        case .getFiles: String(localized: "Files")
        case .other(let word): word
        }
    }

    var symbol: String {
        switch kind {
        case .start, .resume: "play"
        case .startFromDisk, .growDisk: "internaldrive"
        case .suspend: "moon.zzz"
        case .restart: "arrow.clockwise"
        case .shutDown: "power"
        case .forceStop: "xmark.octagon"
        case .endSession: "stop.circle"
        case .undoSession, .revert: "arrow.uturn.backward"
        case .takeSnapshot, .takeSnapshotWithoutMemory: "camera"
        case .clone: "plus.square.on.square"
        case .rename: "pencil"
        case .changeSettings, .changeNetwork: "gear"
        case .openTerminal: "terminal"
        case .acceptHostKeys: "key"
        case .sendFiles, .getFiles: "folder"
        case .delete, .deleteSnapshot: "trash"
        case .other: "questionmark.circle"
        }
    }

    // Red for whatever loses something.
    var role: ButtonRole? {
        switch kind {
        case .startFromDisk, .forceStop, .undoSession, .revert, .delete, .deleteSnapshot: .destructive
        default: nil
        }
    }
}

extension ActionModel.Question {
    var title: String {
        let name = request.name
        return switch topic {
        case .startFromDisk: String(localized: "Start “\(name)” from its disk?")
        case .forceStop: String(localized: "Force “\(name)” to stop?")
        case .delete: String(localized: "Delete “\(name)”?")
        case .undoSession(let undo): String(localized: "Undo \(undo.agent)’s session on “\(name)”?")
        case .revert(let snapshot, _, _, _): String(localized: "Revert “\(name)” to “\(snapshot.title)”?")
        case .deleteSnapshot(let snapshot): String(localized: "Delete “\(snapshot.title)”?")
        case .deleteCreation(isRunning: true): String(localized: "Stop creating “\(name)”?")
        case .deleteCreation: String(localized: "Remove “\(name)”?")
        case .newTPM: String(localized: "Give the copy a new TPM?")
        case .stall(let problem): problem.title
        }
    }

    var message: String {
        switch topic {
        case .startFromDisk:
            return String(localized: "Its saved memory is discarded, with what was open in it. You can’t undo this.")
        case .forceStop(let warning): return warning.text
        case .delete(snapshotCount: 0): return String(localized: "Its disk is deleted. You can’t undo this.")
        case .delete(let count):
            return String(localized: "Its disk and its \(count) snapshots are deleted. You can’t undo this.")
        case .undoSession(let undo):
            return [
                String(
                    localized:
                        "Its disks return to \(undo.returnsTo.shortMoment). Changes since then are lost, yours included."
                ),
                undo.turnsOff ? String(localized: "It’s turned off without shutting down.") : nil,
                undo.copiedFiles ? String(localized: "Files copied to the Mac stay there.") : nil,
                undo.savesFirst.text(because: nil),
            ].compactMap(\.self).joined(separator: " ")
        case .revert(let snapshot, let savesFirst, let problem, let turnsOff):
            return [
                String(localized: "What it wrote since \(snapshot.createdAt.shortMoment) is lost."),
                turnsOff ? String(localized: "It’s turned off without shutting down.") : nil,
                savesFirst.text(because: problem),
            ].compactMap(\.self).joined(separator: " ")
        case .deleteSnapshot(let snapshot):
            guard let bytes = snapshot.reclaimableBytes else { return String(localized: "You can’t undo this.") }
            return String(localized: "This frees at least \(Sizes.disk(bytes)). You can’t undo this.")
        case .deleteCreation:
            return String(localized: "What was downloaded and installed so far is deleted. You can’t undo this.")
        case .newTPM:
            return String(
                localized:
                    "A TPM can’t be copied. In the copy, Windows asks for its BitLocker recovery key, and Windows Hello is set up again."
            )
        case .stall(let problem):
            return problem.detail ?? String(localized: "The machine stands still until it is done.")
        }
    }

    var button: String {
        switch topic {
        case .startFromDisk: String(localized: "Start From Disk")
        case .forceStop: String(localized: "Force Stop")
        case .delete, .deleteSnapshot: String(localized: "Delete")
        case .undoSession: String(localized: "Undo Session")
        case .revert: String(localized: "Revert")
        case .deleteCreation(isRunning: true): String(localized: "Stop Creating")
        case .deleteCreation: String(localized: "Remove")
        case .newTPM: String(localized: "Clone", comment: "A button: copy a machine")
        case .stall: String(localized: "Continue")
        }
    }

    var role: ButtonRole? {
        switch topic {
        case .newTPM, .stall: nil
        default: .destructive
        }
    }
}

extension ForceStopWarning? {
    fileprivate var text: String {
        switch self {
        case .breaksShutdown:
            String(
                localized:
                    "Its system hasn’t finished shutting down. If the machine stops now, the system may not start normally, and unsaved work in it is lost."
            )
        case .breaksUpdate:
            String(
                localized:
                    "Its system is installing updates. If the machine stops now, the system may not start again. Force Stop only if it has stopped making progress."
            )
        case .losesUnsavedWork, nil:
            String(
                localized: "The machine stops at once, as a computer that loses power does. Unsaved work in it is lost."
            )
        }
    }
}

extension SavedFirst {
    fileprivate func text(because problem: MacProblem?) -> String? {
        switch self {
        case .disk: String(localized: "OSMates saves the disk first.")
        case .diskAndMemory: String(localized: "OSMates saves the machine as it is first.")
        case .nothing:
            problem.map { String(localized: "Nothing is saved first. \($0.title)") }
                ?? String(localized: "Nothing is saved first.")
        case .other: nil
        }
    }
}

extension Date {
    // The time alone for today.
    var shortMoment: String {
        Calendar.current.isDateInToday(self)
            ? formatted(.dateTime.hour().minute()) : formatted(.dateTime.month().day().hour().minute())
    }
}

extension ActionModel.Request {
    // What the person confirms, beside Touch ID or the passcode.
    var reason: String {
        switch order {
        case .machine(_, let order): order.reason(for: name)
        case .deleteCreation(_, wasRunning: false):
            String(localized: "Remove “\(name)”", comment: "Confirmed with Touch ID")
        default: String(localized: "Stop creating “\(name)”", comment: "What a person confirms with Touch ID")
        }
    }

    // Over the Mac's words for why.
    var failedTitle: String {
        switch order {
        case .create: return String(localized: "“\(name)” Wasn’t Created")
        case .resumeCreation: return String(localized: "“\(name)” Can’t Go On")
        case .deleteCreation(_, wasRunning: true): return String(localized: "“\(name)” Wasn’t Stopped")
        case .deleteCreation: return String(localized: "“\(name)” Wasn’t Removed")
        case .cancelJob: return String(localized: "That Wasn’t Stopped")
        case .machine(_, let order):
            return switch order {
            case .start, .startFromDisk, .resume: String(localized: "“\(name)” Wasn’t Started")
            case .suspend: String(localized: "“\(name)” Wasn’t Suspended")
            case .restart: String(localized: "“\(name)” Wasn’t Restarted")
            case .shutDown, .forceStop: String(localized: "“\(name)” Wasn’t Stopped")
            case .endSession: String(localized: "The Agent’s Session Wasn’t Ended")
            case .delete: String(localized: "“\(name)” Wasn’t Deleted")
            case .clone: String(localized: "“\(name)” Wasn’t Cloned")
            case .undoSession: String(localized: "The Session Wasn’t Undone")
            case .takeSnapshot: String(localized: "The Snapshot Wasn’t Taken")
            case .revert: String(localized: "“\(name)” Wasn’t Reverted")
            case .deleteSnapshot: String(localized: "The Snapshot Wasn’t Deleted")
            case .growDisk: String(localized: "The Disk Wasn’t Changed")
            case .signIn: String(localized: "“\(name)” Wasn’t Signed In")
            }
        }
    }
}

extension MachineOrder {
    fileprivate func reason(for name: String) -> String {
        switch self {
        case .startFromDisk: String(localized: "Start “\(name)” from its disk", comment: "Confirmed with Touch ID")
        case .forceStop: String(localized: "Force “\(name)” to stop", comment: "Confirmed with Touch ID")
        case .delete: String(localized: "Delete “\(name)”", comment: "Confirmed with Touch ID")
        case .undoSession:
            String(localized: "Undo the agent’s session on “\(name)”", comment: "Confirmed with Touch ID")
        case .revert: String(localized: "Revert “\(name)”", comment: "Confirmed with Touch ID")
        case .signIn: String(localized: "Sign in to “\(name)”", comment: "Confirmed with Touch ID")
        case .deleteSnapshot:
            String(localized: "Delete a snapshot of “\(name)”", comment: "Confirmed with Touch ID")
        default: String(localized: "Change “\(name)”", comment: "Confirmed with Touch ID")
        }
    }
}

extension MacProblem {
    // The Mac's words, all of them.
    var text: String { ([title, detail].compactMap(\.self) + fields.map(\.detail)).joined(separator: "\n") }
}

@MainActor extension MacFailure {
    func text(mac: String) -> String {
        if case .refused(let problem) = self { return problem.text }
        if isWithoutAnswer {
            return String(localized: "“\(mac)” didn’t answer.")
        }
        return String(localized: "“\(mac)” can’t be used now.")
    }
}
