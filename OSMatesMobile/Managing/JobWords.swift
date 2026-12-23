import Foundation
import OSMatesMobileDomain

extension MacJob {
    // While it goes on.
    var status: String {
        switch kind {
        case .start, .startFromDisk: String(localized: "Starting…")
        case .suspend: String(localized: "Suspending…")
        case .shutDown: String(localized: "Shutting Down…")
        case .restart: String(localized: "Restarting…")
        case .forceStop: String(localized: "Stopping…")
        case .create: String(localized: "Creating…")
        case .clone: String(localized: "Cloning…")
        case .delete: String(localized: "Deleting…")
        case .snapshot: String(localized: "Taking a Snapshot…")
        case .revert: String(localized: "Reverting…")
        case .deleteSnapshot: String(localized: "Deleting a Snapshot…")
        case .undo: String(localized: "Undoing the Session…")
        case .growDisk: String(localized: "Making the Disk Larger…")
        case .other: title
        }
    }

    // Nil where the step says no more than the status.
    var detail: String? {
        switch (kind, progress.step?.kind) {
        case (.shutDown, .shuttingDown), (.forceStop, .stopping): nil
        default: progress.step?.text
        }
    }

    var failedTitle: String {
        switch kind {
        case .start, .startFromDisk: String(localized: "It Didn’t Start")
        case .suspend: String(localized: "It Wasn’t Suspended")
        case .shutDown, .forceStop: String(localized: "It Didn’t Stop")
        case .restart: String(localized: "It Didn’t Restart")
        case .create: String(localized: "It Wasn’t Created")
        case .clone: String(localized: "It Wasn’t Cloned")
        case .delete: String(localized: "It Wasn’t Deleted")
        case .snapshot: String(localized: "The Snapshot Wasn’t Taken")
        case .revert: String(localized: "It Wasn’t Reverted")
        case .deleteSnapshot: String(localized: "The Snapshot Wasn’t Deleted")
        case .undo: String(localized: "The Session Wasn’t Undone")
        case .growDisk: String(localized: "The Disk Wasn’t Changed")
        case .other: title
        }
    }
}

extension JobProgress.Step {
    var text: String? {
        guard let words else { return nil }
        guard let doneBytes, let totalBytes, totalBytes > 0 else { return words }
        return String(
            localized: "\(words), \(Sizes.disk(doneBytes)) of \(Sizes.disk(totalBytes))",
            comment: "As in: Downloading, 1.8 GB of 3 GB")
    }

    private var words: String? {
        switch kind {
        case .preparing: String(localized: "Preparing")
        case .waiting:
            waitsFor.isEmpty
                ? String(localized: "Waiting")
                : String(localized: "Waiting for \(waitsFor.formatted(.list(type: .and)))")
        case .downloading: String(localized: "Downloading")
        case .verifying: String(localized: "Checking")
        case .expanding: String(localized: "Expanding")
        case .copying: String(localized: "Copying")
        case .installing: String(localized: "Installing")
        case .installingDesktop: String(localized: "Installing the Desktop")
        case .installingGuestAgent: String(localized: "Installing OSMates Agent")
        case .startingSystem: String(localized: "Starting the System")
        case .shuttingDown: String(localized: "Shutting Down")
        case .saving: String(localized: "Saving")
        case .sending: String(localized: "Sending")
        case .receiving: String(localized: "Receiving")
        case .finishing: String(localized: "Finishing")
        case .stopping: String(localized: "Stopping")
        case .other: title
        }
    }
}
