import OSMatesMobileDomain
import OSMatesMobilePresentation
import SwiftUI

@MainActor extension TerminalModel.Ending {
    func words(machine: String, mac: PairedMac?) -> ProblemWords {
        let macName = mac?.name ?? ""
        return switch self {
        case .exited(let status?) where status != 0:
            ProblemWords("Shell Ended", String(localized: "It ended with status \(status)."), symbol: "terminal")
        case .exited:
            ProblemWords("Shell Ended", String(localized: "It’s closed on “\(machine)”."), symbol: "terminal")
        case .lost:
            ProblemWords(
                "Disconnected",
                String(localized: "The connection was lost, and what ran in this shell may have ended with it."),
                symbol: "wifi.exclamationmark")
        case .machineOff: ProblemWords(.machine(MacProblem.machineNotRunning), machine: machine, mac: macName)
        case .machineGone: ProblemWords(.machine(MacProblem.noSuchMachine), machine: machine, mac: macName)
        case .newHostKeys: ProblemWords("The Machine Has New SSH Keys", "", symbol: "key.viewfinder")
        case .mac(let notice):
            ProblemWords("Can’t Reach the Mac", notice.text(mac: macName), symbol: notice.symbol)
        case .refused(let problem): ProblemWords(problem, machine: machine, mac: macName)
        case .otherHost:
            ProblemWords(
                "Not the Expected Machine",
                String(localized: "What answered isn’t the “\(machine)” your Mac knows, so nothing was sent to it."),
                symbol: "exclamationmark.shield")
        case .notAdmitted:
            ProblemWords(
                "The Machine Didn’t Let You In",
                String(localized: "The SSH server of “\(machine)” doesn’t accept this \(Device.name)’s key."),
                symbol: "lock")
        case .failed:
            ProblemWords(
                "No Shell Opened", String(localized: "The SSH server of “\(machine)” didn’t answer as expected."),
                symbol: "terminal")
        }
    }
}

extension MacProblem {
    fileprivate static func machine(_ code: String) -> MacProblem { MacProblem(code: code, title: "") }
}
