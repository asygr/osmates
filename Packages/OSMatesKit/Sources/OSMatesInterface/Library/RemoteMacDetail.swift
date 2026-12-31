import OSMatesApplication
import OSMatesDomain
import OSMatesPresentation
import SwiftUI

// A paired Mac's machines, each in a window of its own with Open, Return or a double-click; one that is off offers
// Start there (ADR-0155, ADR-0279).
public struct RemoteMacDetail: View {
    @Environment(\.libraryHandlers) private var handlers
    private let mac: RemoteMacsModel.Mac
    @State private var selection: RemoteMachine.ID?
    @FocusState private var isFocused: Bool

    public init(mac: RemoteMacsModel.Mac) {
        self.mac = mac
    }

    public var body: some View {
        Group {
            if mac.machines.isEmpty {
                if mac.reachable {
                    MessagePage(symbol: "macwindow", title: RemoteMacWords.noMachines, text: RemoteMacWords.noneMade)
                } else {
                    MessagePage(
                        symbol: "exclamationmark.triangle", title: RemoteMacWords.cannotReach(mac.name),
                        text: mac.problem?.shown.description ?? RemoteMacWords.noAnswer)
                }
            } else {
                list
            }
        }
        .plainToolbar()
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("library.remoteMacDetail")
    }

    private var list: some View {
        List(selection: $selection.focusing($isFocused)) {
            if !mac.reachable {
                Notice(
                    warning: "exclamationmark.triangle.fill",
                    text: [
                        RemoteMacWords.cannotReachNote(mac.name),
                        mac.problem?.shown.description ?? RemoteMacWords.noAnswer,
                        RemoteMacWords.lastSent,
                    ].joined(separator: " ")
                )
                .padding(.vertical, 6)
                .selectionDisabled()
            }
            ForEach(MachineOrder.sorted(mac.machines, name: \.name, id: \.id)) { machine in
                row(machine)
            }
        }
        .pageList()
        .focused($isFocused)
        .contextMenu(forSelectionType: RemoteMachine.ID.self) { chosen in
            if let machine = openable(chosen.first) {
                Button(RemoteMacWords.open) { handlers.openRemote(mac.id, machine) }
            }
        } primaryAction: { chosen in
            if let machine = openable(chosen.first) {
                handlers.openRemote(mac.id, machine)
            }
        }
        .accessibilityIdentifier("library.remoteMac.machines")
    }

    private func row(_ machine: RemoteMachine) -> some View {
        ItemRow(symbol: RemoteMacWords.symbolName(of: machine.system)) {
            Text(verbatim: machine.name)
        } detail: {
            Text(verbatim: RemoteMacWords.line(of: machine))
        } control: {
            Button(RemoteMacWords.open) { handlers.openRemote(mac.id, machine) }
                .disabled(!mac.reachable)
                .help(RemoteMacWords.openHelp)
                .accessibilityLabel(Text(verbatim: RemoteMacWords.open(machine.name)))
                .accessibilityIdentifier("library.remoteMac.open")
        }
        .padding(.vertical, 6)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text(verbatim: machine.name))
    }

    private func openable(_ id: RemoteMachine.ID?) -> RemoteMachine? {
        mac.reachable ? mac.machines.first { $0.id == id } : nil
    }
}

public enum RemoteMacWords {
    public static var noMachines: String { String(localized: "No Machines", bundle: .module) }
    public static var noneMade: String {
        String(localized: "Machines made on that Mac show here.", bundle: .module)
    }
    public static var noAnswer: String { String(localized: "It doesn’t answer on the network.", bundle: .module) }
    public static var lastSent: String { String(localized: "Showing what it last sent.", bundle: .module) }
    public static var open: String { String(localized: "Open", bundle: .module) }
    public static var openHelp: String {
        String(localized: "View and use the machine in a window of this Mac", bundle: .module)
    }

    public static func open(_ machine: String) -> String {
        String(localized: "Open “\(machine)”", bundle: .module)
    }

    // "Linux, Running, codex is using it".
    public static func line(of machine: RemoteMachine) -> String {
        let status = MachineStatus(MachineCondition(machine))
        return [LibraryWords.system(machine.system), status.phase.title(system: machine.system), status.details]
            .filter { !$0.isEmpty }.joined(separator: ", ")
    }

    public static func cannotReach(_ mac: String) -> String {
        String(localized: "Can’t Reach \(mac)", bundle: .module)
    }

    static func cannotReachNote(_ mac: String) -> String {
        String(localized: "Can’t Reach \(mac).", bundle: .module)
    }

    // The sidebar row's second line.
    public static func summary(of mac: RemoteMacsModel.Mac) -> String {
        guard mac.reachable else { return String(localized: "Can’t be reached", bundle: .module) }
        return String(
            localized: "\(mac.machines.count) machines", bundle: .module, comment: "How many machines a paired Mac has")
    }

    public static func symbolName(of system: GuestOperatingSystem?) -> String {
        switch system {
        case .macOS: "desktopcomputer"
        case .windows: "pc"
        case .linux, .freeBSD, .android: "terminal"
        case nil: "questionmark.square.dashed"
        }
    }
}
