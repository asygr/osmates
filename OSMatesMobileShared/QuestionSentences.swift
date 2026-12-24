import Foundation
import OSMatesMobileDomain

// The sentences of the Mac's own panel, in this device's language.
extension AgentQuestion {
    var titleText: String {
        let agent = asker.nameText
        let machine = machineName ?? ""
        return switch subject {
        case .folder(let item) where item.isInto:
            String(localized: "Let \(agent) copy files into “\(item.name)”?", comment: "An agent, a folder")
        case .folder(let item):
            String(localized: "Let \(agent) copy files from “\(item.name)”?", comment: "An agent, a folder")
        case .file(let item) where item.isInto:
            String(localized: "Let \(agent) write “\(item.name)” on your Mac?", comment: "An agent, a file")
        case .file(let item):
            String(localized: "Let \(agent) copy “\(item.name)” from your Mac?", comment: "An agent, a file")
        case .forward(let forwards) where forwards.count == 1:
            String(
                localized: "Let \(agent) forward port \(String(forwards[0].macPort)) of your Mac to “\(machine)”?",
                comment: "An agent, a port, a virtual machine")
        case .forward(let forwards):
            String(
                localized: "Let \(agent) forward \(forwards.count) ports of your Mac to “\(machine)”?",
                comment: "An agent, how many ports, a virtual machine")
        case .destination(let rule, _):
            String(
                localized: "Let \(agent) connect “\(machine)” to \(rule)?",
                comment: "An agent, a virtual machine, an address")
        case .usb(let device):
            String(
                localized: "Let \(agent) attach “\(device.name)” to “\(machine)”?",
                comment: "An agent, a USB device, a virtual machine")
        case .newMachines, .machine, .deleteMachine, .other: noticeText
        }
    }

    var detailText: String {
        switch subject {
        case .newMachines: String(localized: "It can use the machines it makes without asking again.")
        case .machine(let folders) where folders.isEmpty:
            String(localized: "It can see the screen, type, run programs, change files inside, and start or stop it.")
        case .machine(let folders):
            String(
                localized:
                    "It can see the screen, type, run programs, change files inside, and start or stop it. It also reaches the folders of your Mac the machine shares: \(Self.list(folders.map(\.text))).",
                comment: "Ends with a list of folders")
        case .folder(let item) where durations != [.once]:
            String(localized: "\(item.path), for every machine it uses.", comment: "A folder’s path")
        case .folder(let item), .file(let item): item.path
        case .forward(let forwards):
            String(
                localized: "Programs on your Mac will reach the machine there: \(Self.list(forwards.map(\.text))).",
                comment: "Ends with a list of ports")
        case .destination(_, let reason): String(localized: "Its reason: “\(reason)”", comment: "The agent’s words")
        case .usb: String(localized: "Your Mac can’t use the device until it is detached.")
        case .deleteMachine(0):
            String(
                localized: "\(asker.nameText) asks. Its disk is deleted too, and this can’t be undone.",
                comment: "An agent asks to delete a virtual machine")
        case .deleteMachine(let snapshots):
            String(
                localized:
                    "\(asker.nameText) asks. Its disk and every snapshot (\(snapshots)) are deleted too, and this can’t be undone.",
                comment: "An agent asks to delete a virtual machine; how many snapshots")
        case .other: summary
        }
    }

    var allowText: String {
        if isDeletion { return String(localized: "Delete") }
        return durations == [.once] ? String(localized: "Allow Once") : String(localized: "Allow")
    }
    var denyText: String { isDeletion ? Self.keepText : String(localized: "Don’t Allow") }

    static var keepText: String {
        String(
            localized: "question.keep", defaultValue: "Keep",
            comment: "The button that answers no to deleting a virtual machine")
    }

    private static func list(_ items: [String]) -> String { items.formatted(.list(type: .and)) }
}

extension SharedFolder {
    fileprivate var text: String {
        isReadOnly ? String(localized: "\(path) (read-only)", comment: "A folder’s path") : path
    }
}

extension AgentQuestion.Forward {
    fileprivate var text: String {
        let port = "\(macPort)\(transport == "udp" ? " (udp)" : "")"
        guard let guestAddress, guestAddress != "localhost" else { return "\(port) → \(guestPort)" }
        // An IPv6 address stands in brackets before a port.
        let address = guestAddress.contains(":") ? "[\(guestAddress)]" : guestAddress
        return "\(port) → \(address):\(guestPort)"
    }
}

extension AllowDuration {
    var text: String {
        switch self {
        case .once: String(localized: "This Time", comment: "How long an Allow lasts")
        case .session: String(localized: "This Session", comment: "How long an Allow lasts")
        case .day: String(localized: "24 Hours", comment: "How long an Allow lasts")
        case .always: String(localized: "Always", comment: "How long an Allow lasts")
        }
    }
}
