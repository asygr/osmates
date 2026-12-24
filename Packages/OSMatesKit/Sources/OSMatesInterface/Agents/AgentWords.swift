import Foundation
import OSMatesApplication
import OSMatesDomain
import OSMatesPresentation

// What the app says of agents and their permissions beside the questions, which OSMatesDomain words for every surface.
public enum AgentWords {
    public static func name(_ client: AgentClient) -> String {
        client.displayName(in: .app)
    }

    // In a menu item or a sentence that names the agent again.
    static func shortName(_ client: AgentClient) -> String {
        switch client.kind {
        case .team, .apple, .adHoc, .unsigned: "“\(client.name)”"
        case .unidentified, .guest, .remote: name(client)
        }
    }

    // MARK: - A question

    public static var allow: String {
        String(localized: "Allow", bundle: .module)
    }

    static var allowOnce: String {
        String(localized: "Allow Once", bundle: .module)
    }

    public static var dontAllow: String {
        String(localized: "Don’t Allow", bundle: .module)
    }

    // The answer that leaves the machine as it is.
    public static var keep: String {
        String(
            localized: "question.keep", defaultValue: "Keep", bundle: .module,
            comment: "The button that answers no to deleting a virtual machine")
    }

    static var delete: String {
        String(localized: "Delete", bundle: .module)
    }

    // A notification has no pop-up, so it says how long its Allow lasts.
    public static func notice(_ question: ApprovalRequest) -> String {
        let detail = question.detail(in: .app)
        guard !question.isDeletion, let duration = question.durations.first else { return detail }
        let length =
            switch duration {
            case .once: String(localized: "Allow is for this time only.", bundle: .module)
            case .session: String(localized: "Allow lasts for this session.", bundle: .module)
            case .day: String(localized: "Allow lasts for 24 hours.", bundle: .module)
            case .always: String(localized: "Allow lasts until you remove it in Permissions.", bundle: .module)
            }
        return detail + " " + length
    }

    // What VoiceOver says as the panel comes, without the keyboard.
    public static func spoken(_ waiting: WaitingQuestion) -> String {
        [
            waiting.question.title(in: .app), waiting.macName.map(onMac), waiting.question.detail(in: .app),
        ]
        .compactMap(\.self).joined(separator: " ")
    }

    // Every question has an Answer…, so VoiceOver names each by its question.
    static func answer(_ question: ApprovalRequest) -> String {
        String(localized: "Answer: \(question.title(in: .app))", bundle: .module)
    }

    public static func onMac(_ name: String) -> String {
        String(localized: "On “\(name)”", bundle: .module)
    }

    static func moreWaiting(_ count: Int) -> String {
        String(localized: "\(count) more waiting", bundle: .module)
    }

    // MARK: - Permissions

    static func macPath(_ path: String) -> String {
        GuestText.escaped((path as NSString).abbreviatingWithTildeInPath)
    }

    static func machine(_ id: VirtualMachineID, names: [VirtualMachineID: String]) -> String {
        names[id].map { "“\($0)”" } ?? id.description
    }

    static func target(_ target: PermissionTarget, names: [VirtualMachineID: String]) -> String {
        switch target {
        case .newMachines: String(localized: "New Machines", bundle: .module)
        case .folder(let path, _): macPath(path)
        case .machine(let id), .deletion(let id): machine(id, names: names)
        case .forward(let id, let forward):
            String(
                localized: "Port \(String(forward.hostPort)) of this Mac to \(machine(id, names: names))",
                bundle: .module)
        case .destination(let id, let rule):
            String(localized: "\(machine(id, names: names)) to \(rule.description)", bundle: .module)
        case .usb(let id, let device):
            String(localized: "USB device \(device.hexID) to \(machine(id, names: names))", bundle: .module)
        }
    }

    static func access(_ row: PermissionsModel.Row, by client: AgentClient) -> String {
        switch row.id.target {
        case .newMachines: String(localized: "Make machines, and use them", bundle: .module)
        case .machine where client.kind == .guest:
            String(localized: "Take and restore its snapshots", bundle: .module)
        case .machine where row.viewOnly: viewOnly
        case .machine where row.isMade:
            String(localized: "Use, as \(shortName(client)) made it", bundle: .module)
        case .machine: use
        case .folder(_, let access): self.access(access)
        case .forward: String(localized: "Forward a port", bundle: .module)
        case .destination: String(localized: "Connect to a blocked destination", bundle: .module)
        case .usb: String(localized: "Attach a USB device", bundle: .module)
        case .deletion: String(localized: "Delete the machine", bundle: .module)
        }
    }

    static var use: String {
        String(
            localized: "access.use", defaultValue: "Use", bundle: .module,
            comment: "What an agent may do with a virtual machine: use it, the other choice being View Only")
    }

    static var viewOnly: String {
        String(localized: "View Only", bundle: .module)
    }

    static func access(_ access: FolderAccess) -> String {
        switch access {
        case .from: String(localized: "Copy files from it", bundle: .module)
        case .into: String(localized: "Copy files into it", bundle: .module)
        }
    }

    static func lasting(_ lasting: PermissionsModel.Lasting) -> String {
        switch lasting {
        case .session: String(localized: "For its session", bundle: .module)
        case .until(let end): String(localized: "Until \(Formats.precise(end))", bundle: .module)
        case .always: GrantDuration.always.title(in: .app)
        }
    }

    static func kind(_ kind: AgentClient.Kind) -> String {
        switch kind {
        case .team: String(localized: "Signed by its developer", bundle: .module)
        case .apple: String(localized: "Signed by Apple", bundle: .module)
        case .adHoc: String(localized: "Signed without a developer’s certificate", bundle: .module)
        case .unsigned: String(localized: "Not signed", bundle: .module)
        case .unidentified: String(localized: "Not identified", bundle: .module)
        case .guest: String(localized: "Programs in the machine", bundle: .module)
        case .remote: String(localized: "A client over HTTP with a token you made", bundle: .module)
        }
    }

    static func editing(_ client: AgentClient) -> String {
        String(localized: "Permission for \(name(client))", bundle: .module)
    }

    static func removeEverything(for client: AgentClient) -> String {
        String(localized: "Remove Everything for \(shortName(client))…", bundle: .module)
    }

    static func removeEverythingQuestion(_ client: AgentClient) -> String {
        String(localized: "Remove everything \(shortName(client)) may do?", bundle: .module)
    }

    static func failureTitle(_ action: PermissionsModel.Failure.Action) -> String {
        switch action {
        case .save: String(localized: "What the agent may do did not change", bundle: .module)
        case .remove: String(localized: "The permission was not removed", bundle: .module)
        }
    }
}
