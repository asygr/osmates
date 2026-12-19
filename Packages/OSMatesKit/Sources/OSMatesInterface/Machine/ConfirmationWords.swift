import Foundation
import OSMatesDomain
import OSMatesPresentation

// An alert that asks before an action the person cannot take back, as the library and the machine's window both ask
// it: a question for a title, what happens, and the button that acts.
public struct ConfirmationWords: Hashable, Sendable {
    public var title: String
    public var message: String
    public var action: String
    // A second way to go on, as Restart Later.
    public var alternative: String?

    public init(title: String, message: String, action: String, alternative: String? = nil) {
        self.title = title
        self.message = message
        self.action = action
        self.alternative = alternative
    }

    // A machine that shuts down is turned off at once; while Windows works on its shutdown that can leave it unable to
    // start (ADR-0060).
    public static func forceStop(machine: String, warning: StopPolicy.ForceStopWarning) -> ConfirmationWords {
        ConfirmationWords(
            title: String(localized: "Force “\(machine)” to stop?", bundle: .module),
            message: forceStopMessage(warning), action: String(localized: "Force Stop", bundle: .module))
    }

    public static func forceStopMessage(_ warning: StopPolicy.ForceStopWarning) -> String {
        switch warning {
        case .powerCut:
            String(
                localized:
                    "The machine stops at once, as a computer that loses power does. Unsaved work in it is lost.",
                bundle: .module)
        case .shutdown:
            String(
                localized:
                    "Windows has not finished shutting down. If the machine stops now, Windows may not start normally, and unsaved work in it is lost.",
                bundle: .module)
        case .updates:
            String(
                localized:
                    "Windows is installing updates. If the machine stops now, Windows may not start again. Force Stop only if Windows has stopped making progress.",
                bundle: .module)
        }
    }

    // The machine's disks go back to the session's snapshot, the person's changes since then too (ADR-0077 point 10),
    // after the machine is saved as its policy says (ADR-0079). `isRunning` nil: the asker does not know.
    public static func undoAgentSession(
        agent: String, machine: String, returnsTo date: Date, isRunning: Bool?, savedFirst: SavedBeforeRevert?,
        host: String? = nil
    ) -> ConfirmationWords {
        let time = Formats.time(date)
        let turnedOff: String? =
            switch isRunning {
            case true?:
                String(
                    localized:
                        "It’s turned off without shutting down, and writes to shared folders it hadn’t finished are lost too.",
                    bundle: .module)
            case false?: nil
            case nil:
                String(
                    localized:
                        "If it’s running, it’s turned off without shutting down, and writes to shared folders it hadn’t finished are lost too.",
                    bundle: .module)
            }
        let lines: [String?] = [
            String(
                localized: "The disks of “\(machine)” return to \(time). Changes since then are lost, yours included.",
                bundle: .module),
            turnedOff,
            // A paired Mac asks about the copies on the Mac that runs the machine (ADR-0174).
            host.map { host in String(localized: "Copies on “\(host)” stay as they are.", bundle: .module) }
                ?? String(localized: "Copies on this Mac stay as they are.", bundle: .module),
            savedFirst.map(Self.savedFirst),
        ]
        return ConfirmationWords(
            title: String(localized: "Undo \(agent)’s session on “\(machine)”?", bundle: .module),
            message: lines.compactMap(\.self).joined(separator: " "),
            action: String(localized: "Undo Session", bundle: .module))
    }

    // What a revert saves first, by osmatesd's rule (ADR-0079).
    public static func savedFirst(_ saved: SavedBeforeRevert) -> String {
        switch saved {
        case .disk(runningWorkIsLost: true):
            String(localized: "OSMates saves the disk first. Unsaved work in open apps is lost.", bundle: .module)
        case .disk(runningWorkIsLost: false):
            String(localized: "OSMates saves the disk first.", bundle: .module)
        case .wholeMachine:
            String(localized: "OSMates saves the machine as it is first.", bundle: .module)
        case .nothing(.volumeFull):
            String(localized: "OSMates can’t save the current state first, because the disk is full.", bundle: .module)
        case .nothing(.volumeLow):
            String(
                localized: "OSMates can’t save the current state first, because the disk is nearly full.",
                bundle: .module)
        case .nothing(let reason):
            String(localized: "OSMates can’t save the current state first, because \(reason.cause).", bundle: .module)
        case .notAsked:
            String(localized: "Nothing is saved first.", bundle: .module)
        }
    }

    // Allowed Destinations Only on the direct path turns the network off now and applies once OSMates restarts the
    // machine (ADR-0086 decision 6). Its cost in speed goes in the Network Access picker's help tag.
    public static func networkRestart(machine: String) -> ConfirmationWords {
        ConfirmationWords(
            title: String(localized: "Restart “\(machine)” to limit its network?", bundle: .module),
            message: String(
                localized: "Its network is off until OSMates restarts it. Programs in it quit.", bundle: .module),
            action: String(localized: "Restart", bundle: .module),
            alternative: String(localized: "Restart Later", bundle: .module))
    }

    // What goes off, and that each part comes back by hand; a machine with an allowlist may keep it (ADR-0243).
    public static func isolate(machine: String, mayKeepAllowlist: Bool) -> ConfirmationWords {
        let message =
            mayKeepAllowlist
            ? String(
                localized:
                    "Its shared folders, clipboard, drag and drop, USB devices and port forwards turn off. Isolate also blocks its network, and Keep Allowed Destinations leaves its network as it is. Credentials stay granted. You turn each part back on in the machine’s settings.",
                bundle: .module)
            : String(
                localized:
                    "Its shared folders, clipboard, drag and drop, USB devices and port forwards turn off, and its network is blocked. Credentials stay granted. You turn each part back on in the machine’s settings.",
                bundle: .module)
        return ConfirmationWords(
            title: String(localized: "Isolate “\(machine)”?", bundle: .module), message: message,
            action: String(localized: "Isolate", bundle: .module),
            alternative: mayKeepAllowlist ? String(localized: "Keep Allowed Destinations", bundle: .module) : nil)
    }

    public static func relaySpeed(machine: String) -> String {
        String(
            localized:
                "Between “\(machine)” and this Mac that is about a sixth of the usual speed, and downloads use more of the Mac’s processor.",
            bundle: .module)
    }

    // A parked machine starts on no Mac until one moves it, this one included (ADR-0260 point 10).
    public static func park(machine: String, store: String) -> ConfirmationWords {
        ConfirmationWords(
            title: String(localized: "Park “\(machine)”?", bundle: .module),
            message: String(
                localized: """
                    OSMates sends its last checkpoint to “\(store)”. Then any Mac of the store can move it, and it \
                    doesn’t start here until it comes back.
                    """, bundle: .module),
            action: String(localized: "Park", bundle: .module))
    }

    // What a forced move here costs: the other Mac's work since its newest checkpoint, and a copy there that goes on
    // until it reads the store (ADR-0260 point 11).
    public static func forcedMove(_ status: RoamingMachineStatus) -> ConfirmationWords {
        let machine = status.name
        let title =
            if let mac = status.macName {
                String(localized: "Take “\(machine)” from “\(mac)”?", bundle: .module)
            } else {
                String(localized: "Take “\(machine)” from another Mac?", bundle: .module)
            }
        var message: [String] = []
        if let sequence = status.sequence, let at = status.checkpointAt {
            let when = Formats.moment(at, context: .middleOfSentence)
            message.append(
                String(localized: "This Mac takes it as of checkpoint \(sequence), from \(when).", bundle: .module))
        }
        message.append(
            String(
                localized: """
                    What that Mac did since is lost to this copy. If it runs there, it goes on until that Mac reads \
                    the store, and then it’s a copy that no longer starts as the machine.
                    """, bundle: .module))
        if status.unverified != nil {
            message.append(
                String(
                    localized: """
                        The store’s pointer doesn’t verify: someone may have changed it. This Mac takes the newest \
                        checkpoint it can verify.
                        """, bundle: .module))
        }
        return ConfirmationWords(
            title: title, message: message.joined(separator: " "),
            action: String(localized: "Take Machine", bundle: .module))
    }
}
