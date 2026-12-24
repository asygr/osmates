import OSMatesMobileDomain
import OSMatesMobilePresentation
import SwiftUI

// Why nothing inside a machine can be reached, by the code the Mac sent, for a page or an alert.
struct ProblemWords {
    var title: LocalizedStringResource
    var detail: String
    var symbol = "exclamationmark.triangle"

    init(_ title: LocalizedStringResource, _ detail: String, symbol: String = "exclamationmark.triangle") {
        (self.title, self.detail, self.symbol) = (title, detail, symbol)
    }

    init(_ problem: MacProblem, machine: String, mac: String) {
        switch problem.code {
        case MacProblem.machineNotRunning:
            self.init("The Machine Is Off", String(localized: "Start “\(machine)”, then try again."), symbol: "power")
        case MacProblem.machinePaused, MacProblem.machineSuspended:
            self.init(
                "The Machine Is Paused", String(localized: "Resume “\(machine)”, then try again."),
                symbol: "pause.circle")
        case MacProblem.noSuchMachine:
            self.init(
                "Machine Not Found", String(localized: "It isn’t on this Mac anymore."),
                symbol: "questionmark.square.dashed")
        case MacProblem.machineBusy:
            self.init(
                "The Machine Is Busy", String(localized: "“\(mac)” is working on it. Try again when it’s done."),
                symbol: "clock")
        case MacProblem.machineOffline:
            self.init(
                "The Machine’s Disk Isn’t There",
                String(localized: "Connect the drive that “\(machine)” is on to “\(mac)”."),
                symbol: "externaldrive.badge.xmark")
        case MacProblem.guestUnavailable:
            self.init(
                "OSMates Agent Isn’t Running",
                String(
                    localized: "“\(machine)” may still be starting. If it stays like this, install OSMates Agent in it."
                ),
                symbol: "bolt.horizontal.circle")
        case MacProblem.guestNotSignedIn:
            self.init(
                "Nobody Is Signed In", String(localized: "Sign in to “\(machine)” to use its files."), symbol: "lock")
        case MacProblem.guestRefused:
            self.init(
                "The Machine Said No",
                String(localized: "The account signed in to “\(machine)” isn’t allowed to do this."),
                symbol: "hand.raised")
        case MacProblem.noSuchFile:
            self.init(
                "Not There Anymore", String(localized: "It was moved, renamed or deleted in the machine."),
                symbol: "questionmark.folder")
        case MacProblem.outsideHome:
            self.init(
                "Outside the Home Folder", String(localized: "Only what is in the account’s home folder opens here."),
                symbol: "folder.badge.minus")
        case MacProblem.insufficientSpace:
            self.init(
                "The Machine Is Full", String(localized: "Free up some space in “\(machine)”, then try again."),
                symbol: "internaldrive")
        case MacProblem.tooLarge:
            self.init("The File Is Too Large", String(localized: "“\(mac)” doesn’t take files of this size."))
        case MacProblem.sshOff:
            self.init(
                "SSH Is Off",
                String(localized: "The terminal uses SSH. Turn it on in the settings of “\(machine)” on your Mac."),
                symbol: "terminal")
        case MacProblem.tooManyTerminals:
            self.init(
                "Too Many Terminals",
                String(localized: "Close another terminal on this \(Device.name), then try again."),
                symbol: "terminal")
        case MacProblem.callerNotAllowed, MacProblem.managedOff, MacProblem.turnedOff:
            self.init(
                "Not Allowed on This Mac", String(localized: "It’s turned off in the settings of “\(mac)”."),
                symbol: "lock")
        // One a newer Mac has.
        default:
            self.init("That Didn’t Work", String(localized: "“\(mac)” can’t do this now. Try again later."))
        }
    }

    @MainActor init(_ failure: MacFailure, machine: String, mac: PairedMac?) {
        let name = mac?.name ?? ""
        if case .refused(let problem) = failure {
            self.init(problem, machine: machine, mac: name)
        } else if let mac {
            let notice = MacNotice(failure, mac: mac)
            self.init("Can’t Reach the Mac", notice.text(mac: name), symbol: notice.symbol)
        } else {
            self.init("Can’t Reach the Mac", String(localized: "“\(name)” didn’t answer."))
        }
    }
}

struct ProblemView<Actions: View>: View {
    let words: ProblemWords
    @ViewBuilder let actions: Actions

    var body: some View {
        ContentUnavailableView {
            Label {
                Text(words.title)
            } icon: {
                Image(systemName: words.symbol)
            }
        } description: {
            Text(verbatim: words.detail)
        } actions: {
            Group { actions }.pageActions()
        }
    }
}
