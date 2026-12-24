import Foundation
import OSMatesDomain
import OSMatesPresentation

enum AgentAppWords {
    static func state(_ state: AgentApp.State) -> String {
        switch state {
        case .notConnected: String(localized: "Not Connected", bundle: .module)
        case .connected(let profile): String(localized: "Connected with \(profile.title) tools", bundle: .module)
        case .connectedToAnother: String(localized: "Connected to Another Copy of OSMates", bundle: .module)
        case .mixed: String(localized: "Connected in Some of Its Settings", bundle: .module)
        case .unreadable: String(localized: "Settings Can’t Be Read", bundle: .module)
        }
    }

    // Under the app's name: its state, each file's when they differ, or why its settings can't be read, which its
    // section's header says.
    static func detail(of app: AgentApp) -> String {
        switch app.state {
        case .mixed:
            app.files.map { file in
                String(
                    localized: "agent.app.file", defaultValue: "\(file.path): \(state(file.state))", bundle: .module,
                    comment: "A settings file's path, then whether it is connected")
            }
            .joined(separator: "\n")
        case .unreadable(let reason):
            reason
        case .notConnected, .connected, .connectedToAnother:
            state(app.state)
        }
    }

    // The row's button, with the app's name for VoiceOver, since every row has one.
    static func connect(_ app: AgentApp) -> String {
        app.isConnected
            ? String(localized: "Change “\(app.name)”…", bundle: .module)
            : String(localized: "Connect “\(app.name)”…", bundle: .module)
    }

    static func nextStep(_ step: AgentApp.NextStep, app: String) -> String {
        switch step {
        case .newSession: String(localized: "Then start a new \(app) session.", bundle: .module)
        case .restart: String(localized: "Then restart \(app).", bundle: .module)
        case .reloadThenStart:
            String(localized: "Then reload \(app) and start osmates in its list of MCP servers.", bundle: .module)
        }
    }

    static func done(_ done: AgentAppsModel.Done) -> String {
        let app = done.app.name
        let next = nextStep(done.app.nextStep, app: app)
        return switch done.action {
        case .connect: String(localized: "Connected \(app). \(next)", bundle: .module)
        case .change: String(localized: "Changed \(app). \(next)", bundle: .module)
        case .disconnect: String(localized: "Disconnected \(app). \(next)", bundle: .module)
        }
    }

    static func title(_ sheet: AgentAppsModel.Sheet) -> String {
        let app = sheet.app.name
        return switch sheet.action {
        case .connect: String(localized: "Connect \(app)", bundle: .module)
        case .change: String(localized: "Change \(app)’s Tools", bundle: .module)
        case .disconnect: String(localized: "Disconnect \(app)", bundle: .module)
        }
    }

    // Only a file that is there has a copy to keep.
    static func lead(_ sheet: AgentAppsModel.Sheet) -> String {
        let app = sheet.app.name
        let keepsCopy = sheet.plan?.changes.contains { $0.backup != nil } == true
        return switch sheet.action {
        case .connect where keepsCopy:
            String(localized: "OSMates adds itself to \(app)’s settings and keeps a copy first.", bundle: .module)
        case .connect:
            String(localized: "OSMates adds itself to \(app)’s settings.", bundle: .module)
        case .change:
            String(localized: "Choose what \(app) may do with your machines.", bundle: .module)
        case .disconnect:
            String(localized: "Removes OSMates’ entry from \(app)’s settings.", bundle: .module)
        }
    }

    // The file's name when it is all that changes.
    // The one file the plan changes, which the disclosure's title then names; nil where each change names its own.
    static func onlyFile(_ plan: AgentAppPlan) -> String? {
        guard let change = plan.changes.first, plan.changes.count == 1, plan.commands.isEmpty,
            plan.removedFolders.isEmpty
        else { return nil }
        return change.file
    }

    static func changes(_ plan: AgentAppPlan) -> String {
        if let file = onlyFile(plan) {
            return String(localized: "What changes in \(file)", bundle: .module)
        }
        return plan.changes.isEmpty && plan.removedFolders.isEmpty
            ? String(localized: "What OSMates runs", bundle: .module)
            : String(localized: "What changes", bundle: .module)
    }

    static func symbol(_ profile: AgentProfile) -> String {
        switch profile {
        case .readOnly: "eye"
        case .operator: "cursorarrow.rays"
        case .full: "square.stack.3d.up"
        }
    }
}
