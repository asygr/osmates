import OSMatesMobileDomain
import OSMatesMobilePresentation
import SwiftUI

@MainActor extension TerminalModel.Ending {
    func words(machine: String, mac: PairedMac?) -> PageWords {
        let macName = mac?.name ?? ""
        return switch self {
        case .exited(let status?) where status != 0:
            PageWords("Shell Ended", String(localized: "It ended with status \(status)."), symbol: "terminal")
        case .exited:
            PageWords("Shell Ended", String(localized: "It’s closed on “\(machine)”."), symbol: "terminal")
        case .lost:
            PageWords(
                "Disconnected",
                String(localized: "The connection was lost, and what ran in this shell may have ended with it."),
                symbol: "wifi.exclamationmark")
        case .machineOff:
            PageWords(
                "The Machine Is Off", String(localized: "Start “\(machine)”, then try again."), symbol: "power")
        case .machineGone:
            PageWords(
                "Machine Not Found", String(localized: "It isn’t on this Mac anymore."),
                symbol: "questionmark.square.dashed")
        case .newHostKeys: PageWords("The Machine Has New SSH Keys", "", symbol: "key.viewfinder")
        case .mac(let notice):
            PageWords("Can’t Reach the Mac", notice.text(mac: macName), symbol: notice.symbol)
        case .refused(let problem): PageWords("No Shell Opened", problem.text, symbol: "terminal")
        case .otherHost:
            PageWords(
                "Not the Expected Machine",
                String(localized: "What answered isn’t the “\(machine)” your Mac knows, so nothing was sent to it."),
                symbol: "exclamationmark.shield")
        case .notAdmitted:
            PageWords(
                "The Machine Didn’t Let You In",
                String(localized: "The SSH server of “\(machine)” doesn’t accept this \(Device.name)’s key."),
                symbol: "lock")
        case .failed:
            PageWords(
                "No Shell Opened", String(localized: "The SSH server of “\(machine)” didn’t answer as expected."),
                symbol: "terminal")
        }
    }
}
