import Foundation
import OSMatesMobileClient
import OSMatesMobileDomain
import OSMatesMobilePresentation

extension MacProblem {
    // What happened and what to do, in the app's own words. No default for a code of the contract: a new one doesn't
    // compile without words.
    var words: String {
        switch known {
        // Any operation
        case .deviceNotPaired: String(localized: "Your Mac doesn’t know this device anymore. Add the Mac again.")
        case .callerNotAllowed: String(localized: "This isn’t allowed from this device.")
        case .confirmationRequired, .confirmationInvalid:
            String(localized: "Your Mac couldn’t confirm that it’s you. Try again.")
        case .turnedOff:
            String(localized: "Remote access is off on your Mac. Turn it on in OSMates > Settings > Remote.")
        case .tooManyRequests: String(localized: "Too many requests were sent. Try again in a minute.")
        case .invalidRequest: String(localized: "Your Mac can’t use this. Change it, then try again.")
        case .tooLarge: String(localized: "This is too large for your Mac. Send something smaller.")
        case .noSuchOperation: String(localized: "Update OSMates on your Mac to use this.")
        case .idempotencyKeyInUse: String(localized: "Your Mac is still working on this.")
        case .changedSinceShown: String(localized: "This changed on your Mac. Look at it again, then try again.")
        case .editionRequired: String(localized: "The edition of OSMates on your Mac doesn’t include this.")
        case .managedOff: String(localized: "Your organization doesn’t allow this on your Mac.")
        case .updatePending: String(localized: "OSMates has to finish an update. Open it on your Mac, then try again.")
        case .clientTooOld: String(localized: "This app needs an update to do this.")
        case .serviceUnavailable, .auditUnavailable:
            String(localized: "Your Mac can’t answer this now. Try again in a minute.")
        case .internalError: String(localized: "Something went wrong on your Mac.")
        // Any operation on a machine
        case .noSuchMachine: String(localized: "This machine isn’t on your Mac anymore.")
        case .machineBusy: String(localized: "The machine is busy. Try again when it’s done.")
        case .machineNotAnswering: String(localized: "The machine doesn’t answer. Look at it on your Mac.")
        case .machineNotRunning: String(localized: "The machine is off. Start it, then try again.")
        case .machineRunning: String(localized: "The machine is running. Shut it down first.")
        case .machinePaused: String(localized: "The machine is paused. Try again once it runs.")
        case .machineSuspended: String(localized: "The machine is suspended. Start it, then try again.")
        case .machineOffline:
            String(localized: "The machine’s drive isn’t connected. Connect it to your Mac, then try again.")
        case .machineInUse: String(localized: "The machine is in use somewhere else, such as on another Mac.")
        case .isTemplate: String(localized: "This is a template. Clone it to get a machine that runs.")
        case .insufficientSpace:
            String(localized: "There isn’t enough free space. Free some up on your Mac or in the machine.")
        // Pairing and devices
        case .pairingClosed, .pairingSecretWrong, .noSuchPairing, .commitmentBroken:
            String(localized: "This code isn’t valid anymore. Show a new one on your Mac, then scan it.")
        case .pairingBusy:
            String(localized: "Another device is asking, or this one asked too often. Try again in a minute.")
        case .keyInUse: String(localized: "Another device uses these keys. Remove it on your Mac, then try again.")
        case .notAnIPhone: String(localized: "Your Mac knows this device as something other than an iPhone.")
        // Jobs
        case .noSuchJob: String(localized: "Your Mac doesn’t know this work anymore. It may be done.")
        case .notCancellable: String(localized: "This can’t be stopped anymore.")
        case .cancelDeletesMachine:
            String(localized: "Your Mac is still making this machine. Delete the machine to stop it.")
        // Power
        case .macOSMachineLimit:
            String(localized: "A Mac runs at most two macOS machines at once. Shut one down, then try again.")
        case .suspensionNotRestored, .suspensionUnreadable:
            String(localized: "The machine’s saved memory can’t be used. Start it from its disk.")
        case .cannotSuspend: String(localized: "The machine can’t be suspended now. Shut it down instead.")
        case .notPaused: String(localized: "The machine isn’t paused.")
        case .notPausedByPerson:
            String(localized: "OSMates paused this machine by itself. It goes on once your Mac can run it.")
        // Creating, cloning and moving
        case .machineExists: String(localized: "Your Mac has a machine with this name. Choose another name.")
        case .creationExists: String(localized: "Your Mac is making a machine with this name. Choose another name.")
        case .imageUnavailable: String(localized: "Your Mac can’t get this system now. Try again later.")
        case .noSuchSystem: String(localized: "Your Mac doesn’t offer this system anymore.")
        case .noSuchCreation: String(localized: "Your Mac isn’t making this machine anymore.")
        case .creationNeedsMac: String(localized: "This needs an installation file. Choose it in OSMates on your Mac.")
        case .creationFailed: String(localized: "Your Mac couldn’t make the machine.")
        case .newTPMNeeded: String(localized: "A TPM can’t be copied, so the copy needs a new one.")
        case .moveUnavailable: String(localized: "The machine can’t be moved now.")
        case .noSuchTarget: String(localized: "Your Mac isn’t paired with that Mac anymore.")
        case .notParked: String(localized: "The machine isn’t between two Macs.")
        case .arrivalsOff: String(localized: "Your Mac doesn’t take machines from this device.")
        // Agent
        case .noAgent: String(localized: "No agent uses this machine now.")
        case .nothingToUndo: String(localized: "There is no agent’s session to undo.")
        // Screen
        case .noPicture: String(localized: "There is no picture of this screen.")
        case .noDisplay: String(localized: "This machine has no screen.")
        case .tooManyViews: String(localized: "Close this machine’s screen on another device, then try again.")
        case .controlNeeded: String(localized: "An agent uses this machine. Take control, then try again.")
        case .clipboardOff:
            String(localized: "The machine doesn’t share its clipboard. Its settings on your Mac turn that on.")
        case .clipboardEmpty: String(localized: "There is no text on the machine’s clipboard.")
        case .noKeptPassword: String(localized: "OSMates doesn’t have the machine’s password. Sign in on its screen.")
        // Guest
        case .guestUnavailable:
            String(localized: "OSMates Agent doesn’t run in the machine. Wait a moment, or install it there.")
        case .guestNotSignedIn: String(localized: "Nobody is signed in to the machine. Sign in, then try again.")
        case .guestRefused: String(localized: "The account signed in to the machine isn’t allowed to do this.")
        case .noSuchFile: String(localized: "It was moved, renamed or deleted in the machine.")
        case .outsideHome: String(localized: "Only what is in the account’s home folder opens here.")
        case .uploadStopped:
            String(localized: "The file stopped on its way, so the machine didn’t get it. Send it again.")
        // Snapshots and settings
        case .noSuchSnapshot: String(localized: "This snapshot isn’t on your Mac anymore.")
        case .snapshotNameInUse: String(localized: "Another snapshot has this name. Choose another name.")
        case .snapshotFailed: String(localized: "Something went wrong with the snapshot.")
        case .memoryNotSaved: String(localized: "The machine’s memory couldn’t be saved. Leave the memory out.")
        case .diskFragmented:
            String(localized: "The machine’s disk is in many pieces, so Windows may stop answering for a while.")
        case .settingNeedsMachineOff: String(localized: "Shut the machine down to change this.")
        case .diskNotGrowable: String(localized: "This machine’s disk can’t be made larger.")
        // Terminal
        case .sshOff: String(localized: "SSH is off. Turn it on in the machine’s settings on your Mac.")
        case .hostKeyChanged: String(localized: "The machine shows other SSH keys than before.")
        case .tooManyTerminals: String(localized: "Too many terminals are open. Close one, then try again.")
        // Recordings
        case .noSuchRecording: String(localized: "This recording isn’t on your Mac anymore.")
        case .noSuchMedia: String(localized: "Your Mac doesn’t have this picture or video anymore.")
        // Questions
        case .noSuchQuestion, .questionClosed: String(localized: "This question is over.")
        case .questionExpired: String(localized: "The time to answer is up.")
        case .questionChanged: String(localized: "The question changed. Read it again, then answer.")
        case .notOffered: String(localized: "This answer isn’t offered anymore. Read the question again.")
        case .notificationsUnavailable: String(localized: "Your Mac can’t send notifications now.")
        // A browser's, or one that this app can only get by a mistake of its own. Then one of a newer Mac.
        case .signInNeeded, .idempotencyKeyMissing, .idempotencyKeyReused, .noSuchTicket, .badToken, .inviteInvalid,
            .ticketExpired, .passkeyInvalid, .pushServiceUnknown, .cloudClientsOff, .clientRequestInvalid, nil:
            String(localized: "Your Mac can’t do this now. Try again later.")
        }
    }

    // With the Mac's English after it where the code alone doesn't tell what is wrong.
    var text: String {
        let detail =
            switch known {
            case .invalidRequest, .internalError, .machineNotAnswering, .creationFailed, .moveUnavailable,
                .snapshotFailed, .notificationsUnavailable, nil:
                fields.isEmpty ? [title, detail].compactMap(\.self) : fields.map(\.detail)
            default: [String]()
            }
        return ([words] + detail).filter { !$0.isEmpty }.joined(separator: "\n")
    }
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

@MainActor extension AnswerFailure {
    func text(mac: String) -> String {
        switch self {
        case .notSent: String(localized: "“\(mac)” didn’t get your answer. Check the connection, then answer again.")
        case .gone: String(localized: "This question isn’t on “\(mac)” anymore.")
        case .refused(let failure): failure.text(mac: mac)
        }
    }
}

@MainActor extension MacNotice {
    // For a line under the Mac's name.
    var shortText: String {
        switch self {
        case .noNetwork: String(localized: "No network")
        case .localNetworkOff: String(localized: "Local Network is off")
        case .vpnNeeded, .unreachable, .otherComputer, .refused: String(localized: "Can’t be reached")
        case .removed: String(localized: "Removed this \(Device.name)")
        case .maybeRemoved: String(localized: "May have removed this \(Device.name)")
        case .updateMac: String(localized: "Needs an update of OSMates")
        case .updateApp: String(localized: "This app needs an update")
        case .keysGone, .keysUnavailable: String(localized: "Can’t use this \(Device.name)’s keys")
        }
    }
}
