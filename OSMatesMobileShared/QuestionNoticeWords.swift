import Foundation
import OSMatesMobileDomain

nonisolated extension Asker {
    // Named as the Mac's own question names it.
    var nameText: String {
        let program =
            switch identity {
            case .signed(let signer?):
                String(localized: "“\(name)” by \(signer)", comment: "An agent and its developer")
            case .signed(nil), .apple, .unknown: "“\(name)”"
            case .adHoc, .unsigned: String(localized: "“\(name)” (unverified)", comment: "An agent nobody signed")
            case .unidentified:
                String(localized: "an unidentified program", comment: "Names an agent within a question")
            case .guest: name
            case .remote: String(localized: "token “\(name)”", comment: "Names an agent by the token it uses")
            }
        guard let device else { return program }
        return String(localized: "\(program) on “\(device)”", comment: "An agent and the Mac it runs on")
    }
}

nonisolated extension AgentQuestion {
    // For a locked screen: without a path, an address, a device's name or the agent's reason.
    var noticeText: String {
        let agent = asker.nameText
        let machine = machineName ?? ""
        return switch subject {
        case .newMachines: String(localized: "Let \(agent) make virtual machines?")
        case .machine: String(localized: "Let \(agent) use “\(machine)”?", comment: "An agent, a virtual machine")
        case .folder(let item) where item.isInto:
            String(localized: "Let \(agent) copy files into a folder of your Mac?")
        case .folder: String(localized: "Let \(agent) copy files from a folder of your Mac?")
        case .file(let item) where item.isInto: String(localized: "Let \(agent) write a file on your Mac?")
        case .file: String(localized: "Let \(agent) copy a file from your Mac?")
        case .forward: String(localized: "Let \(agent) forward ports of your Mac to “\(machine)”?")
        case .destination: String(localized: "Let \(agent) connect “\(machine)” to a blocked address?")
        case .usb: String(localized: "Let \(agent) attach a USB device to “\(machine)”?")
        case .deleteMachine: String(localized: "Delete “\(machine)”?")
        case .other: title
        }
    }
}
