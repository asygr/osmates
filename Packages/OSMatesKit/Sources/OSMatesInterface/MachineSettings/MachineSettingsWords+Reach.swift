import Foundation
import OSMatesDomain

// What a machine reaches past its disks, in the General pane (ADR-0243).
extension MachineSettingsWords {
    public static func title(of mode: EgressMode) -> String {
        switch mode {
        case .open:
            String(
                localized: "network.open", defaultValue: "Open", bundle: .module,
                comment: "A machine's network access has no limits")
        case .allowlist: String(localized: "Allowed Destinations Only", bundle: .module)
        case .blocked: String(localized: "Blocked", bundle: .module)
        }
    }

    static let reachShares = String(localized: "Shared Folders", bundle: .module)
    static let reachClipboard = String(localized: "Clipboard", bundle: .module)
    static let reachDragAndDrop = String(localized: "Drag and Drop", bundle: .module)
    static let reachMacPrinter = String(localized: "This Mac’s Printers", bundle: .module)
    static let reachNetwork = String(localized: "Network Access", bundle: .module)
    static let reachCredentials = String(localized: "Credentials", bundle: .module)
    static let reachUSB = String(localized: "USB Devices", bundle: .module)
    static let reachForwards = String(localized: "Port Forwards", bundle: .module)
    static let reachAgents = String(localized: "Agents", bundle: .module)

    static func listed(_ items: [String]) -> String {
        items.isEmpty
            ? String(localized: "None", bundle: .module)
            : items.formatted(.list(type: .and, width: .short))
    }

    static func shares(_ shares: [MachineReach.Share]) -> String {
        listed(
            shares.map { share in
                share.readOnly
                    ? String(localized: "\(share.name) (Read Only)", bundle: .module)
                    : share.name
            })
    }

    static func onOff(_ on: Bool) -> String {
        on ? String(localized: "On", bundle: .module) : String(localized: "Off", bundle: .module)
    }

    static func network(_ network: MachineReach.Network) -> String {
        switch network.mode {
        case .open, .blocked: title(of: network.mode)
        case .allowlist:
            String(
                AttributedString(
                    localized: "Allowed Destinations Only, ^[\(network.rules) rule](inflect: true)", bundle: .module
                ).characters)
        }
    }

    static func forwards(_ forwards: [PortForward]) -> String {
        listed(
            forwards.map { forward in
                let transport = forward.transport == .udp ? "/udp" : ""
                return "\(forward.hostPort)\(transport) → \(forward.guest.endpoint(forward.guestPort))"
            })
    }

    static func reachFooter(_ reach: MachineReach, machine: String, isMobile: Bool) -> String {
        if reach.reachesNothing {
            return String(
                localized: "“\(machine)” reaches nothing past its disks. Turn each part back on in its pane.",
                bundle: .module)
        }
        if isMobile {
            return String(
                localized:
                    "Isolate turns off drag and drop and port forwards, and blocks the network or keeps its allowed destinations.",
                bundle: .module)
        }
        return String(
            localized:
                "Isolate turns off the shared folders, clipboard, drag and drop, printing to this Mac’s printers, USB devices and port forwards, and blocks the network or keeps its allowed destinations.",
            bundle: .module)
    }
}
