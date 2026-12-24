import Foundation

// What a job does now. The app words each in the person's language; the command line, MCP and the JSON have its
// English (ADR-0275).
public enum JobActivity: Codable, Hashable, Sendable {
    // Of a job only an agent or a script follows, and where the guest or a server speaks.
    case text(HostText)
    case creation(CreationStep, paused: FailureReason?)
    case movingMachine(String, volume: String)
    case movingImageCache
    case copied(UInt64, of: UInt64)
    case checked(UInt64, of: UInt64)
    case exporting(machine: String, disk: Int)
    case exported(UInt64, of: UInt64)
    case growingDisk(machine: String)
    case movingRecoveryContainer
    case takingCheckpoint(machine: String)
    case sending(machine: String, UInt64, of: UInt64)
    case receiving(machine: String)
    case received(machine: String, UInt64, of: UInt64)
    // In chunks.
    case prefetching(machine: String, Int, of: Int)
    case savingSnapshot(machine: String, SnapshotOrigin)
    case shuttingDown(machine: String)
    case firmware(FirmwareActivity, machine: String)
    case checkingForMacOSUpdates(machine: String)
    // The update's title is Software Update's in the guest.
    case installingMacOSUpdate(String, machine: String, snapshot: SnapshotRecord)
    case waitingForMacOSRestart(machine: String)

    public func text(in words: Wording) -> HostText {
        switch self {
        case .text(let text): text
        case .creation(let step, nil): HostText(host: step.description(in: words))
        case .creation(let step, let reason?):
            words.text("\(step.description(in: words)), paused: \(words.reason(reason))")
        case .movingMachine(let machine, let volume): words.text("Moving \(machine) to \(volume)")
        case .movingImageCache: words.text("Moving the image cache")
        case .copied(let done, let total): words.text("Copied \(words.fileSize(done)) of \(words.fileSize(total))")
        case .checked(let done, let total):
            words.text("Checked \(words.fileSize(done)) of \(words.fileSize(total)) of the copy")
        case .exporting(let machine, let disk): words.text("Exporting disk \(disk) of \(machine)")
        case .exported(let done, let total):
            words.text(
                """
                Exporting the disk, \(CreationStep.gigabytes(done, in: words)) of \
                \(CreationStep.gigabytes(total, in: words)) GB
                """)
        case .growingDisk(let machine): words.text("Growing the disk image of \(machine)")
        case .movingRecoveryContainer: words.text("Moving macOS' recovery container to the disk's end")
        case .takingCheckpoint(let machine): words.text("Taking \(machine)'s checkpoint")
        case .sending(let machine, let done, let total):
            words.text(
                "Sending \(machine): \(words.fileSize(done, style: .binary)) of \(words.fileSize(total, style: .binary))"
            )
        case .receiving(let machine): words.text("Receiving \(machine)")
        case .received(let machine, let done, let total):
            words.text(
                """
                Receiving \(machine): \(words.fileSize(done, style: .binary)) of \
                \(words.fileSize(total, style: .binary))
                """)
        case .prefetching(let machine, let done, let total):
            words.text("Prefetching \(machine): \(done) of \(total) chunks")
        case .savingSnapshot(let machine, let origin):
            words.text("Saving \(machine) as snapshot \"\(origin.automaticName(in: words) ?? "")\"")
        case .shuttingDown(let machine): words.text("Shutting down \(machine)")
        case .firmware(let activity, let machine): activity.text(machine: machine, in: words)
        case .checkingForMacOSUpdates(let machine): words.text("Checking for macOS updates in \(machine)")
        case .installingMacOSUpdate(let title, let machine, let snapshot):
            words.text(
                """
                Installing \(words.guest(title)) in \(machine) after snapshot "\(snapshot.name(in: words))" \
                (\(snapshot.id.uuidString)); macOS restarts the machine to finish
                """)
        case .waitingForMacOSRestart(let machine):
            words.text("Waiting for macOS in \(machine) to come back from its restart")
        }
    }
}

// The steps of a Windows machine's firmware update (ADR-0172).
public enum FirmwareActivity: Codable, Hashable, Sendable {
    case downloading
    case replacing
    case startingToSuspendBitLocker
    case shuttingDownWithBitLockerSuspended
    case startingOnNewFirmware
    case startingOnOldFirmware
    case resumingBitLocker

    func text(machine: String, in words: Wording) -> HostText {
        switch self {
        case .downloading: words.text("Getting the newest EDK2 for \(machine)")
        case .replacing: words.text("Replacing the firmware of \(machine)")
        case .startingToSuspendBitLocker:
            words.text("Starting \(machine) without a window to ask Windows to suspend BitLocker")
        case .shuttingDownWithBitLockerSuspended:
            words.text("Shutting down \(machine) with BitLocker suspended for one start")
        case .startingOnNewFirmware: words.text("Starting \(machine) without a window on its new firmware")
        case .startingOnOldFirmware: words.text("Starting \(machine) without a window on its old firmware")
        case .resumingBitLocker: words.text("Asking Windows on \(machine) to resume BitLocker")
        }
    }
}
