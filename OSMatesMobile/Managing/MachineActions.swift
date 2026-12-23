import OSMatesMobileDomain
import OSMatesMobilePresentation
import SwiftUI

// One thing the Mac offers for a machine. What it can't do now says why, in the Mac's words.
struct ActionButton: View {
    enum Place { case menu, row }

    let action: MachineAction
    let machine: MachineSummary
    let macID: String
    var place = Place.menu
    @Environment(AppModel.self) private var app
    @Environment(ActionModel.self) private var actions
    @Environment(Navigation.self) private var navigation

    var body: some View {
        Button(role: action.role) {
            perform()
        } label: {
            switch place {
            case .row: Label(action.title, systemImage: action.symbol)
            case .menu:
                Text(verbatim: action.title)
                // A second text of a menu's item stands small under the first.
                if !action.isAvailable, let problem = action.problem { Text(verbatim: problem.title) }
                Image(systemName: action.symbol)
            }
        }
        .disabled(!action.isAvailable || app.library.isSending(to: machine.id, on: macID))
    }

    private func perform() {
        let reference = MachineReference(macID: macID, machineID: machine.id)
        switch action.kind {
        case .clone: navigation.cloning = CloneSource(reference)
        case .rename: navigation.renaming = reference
        case .takeSnapshot, .takeSnapshotWithoutMemory: navigation.snapshotting = reference
        default: Task { await actions.begin(action, of: machine, on: macID) }
        }
    }
}

extension MachineSummary {
    private static let power: [MachineAction.Kind] = [
        .start, .resume, .startFromDisk, .suspend, .restart, .shutDown, .forceStop,
    ]

    // What can be done now, or everything with its reason while nothing can.
    var powerActions: [MachineAction] {
        let offered = Self.power.compactMap(action)
        let available = offered.filter(\.isAvailable)
        return available.isEmpty ? offered : available
    }

    // With the memory where the machine can, or without.
    var snapshotAction: MachineAction? {
        [action(.takeSnapshot), action(.takeSnapshotWithoutMemory)].compactMap(\.self)
            .max { !$0.isAvailable && $1.isAvailable }
    }

    // The one a swipe or a row's button does.
    var mainPowerAction: MachineAction? {
        [.start, .resume, .suspend].compactMap(action).first(where: \.isAvailable)
    }
}

struct PowerItems: View {
    let machine: MachineSummary
    let macID: String

    var body: some View {
        let actions = machine.powerActions
        Section {
            ForEach(actions.filter { $0.role == nil }, id: \.kind) {
                ActionButton(action: $0, machine: machine, macID: macID)
            }
        }
        Section {
            ForEach(actions.filter { $0.role != nil }, id: \.kind) {
                ActionButton(action: $0, machine: machine, macID: macID)
            }
        }
    }
}

struct MoreItems: View {
    let machine: MachineSummary
    let macID: String
    @Environment(AppModel.self) private var app

    var body: some View {
        let mac = app.library.mac(macID)
        Section {
            if mac?.can(.snapshots) == true, let action = machine.snapshotAction { button(action) }
            if mac?.can(.cloneMachines) == true, let action = machine.action(.clone) { button(action) }
            if mac?.can(.settings) == true, let action = machine.action(.rename) { button(action) }
        }
        Section {
            ForEach([.endSession, .undoSession].compactMap(machine.action), id: \.kind) { button($0) }
        }
        Section {
            if let action = machine.action(.delete) { button(action) }
        }
    }

    private func button(_ action: MachineAction) -> some View {
        ActionButton(action: action, machine: machine, macID: macID)
    }
}

// The machine page's two menus.
struct MachineMenus: ToolbarContent {
    let machine: MachineSummary
    let macID: String

    var body: some ToolbarContent {
        ToolbarItemGroup(placement: .topBarTrailing) {
            if !machine.powerActions.isEmpty {
                Menu("Power", systemImage: "power") { PowerItems(machine: machine, macID: macID) }
            }
            if !machine.actions.isEmpty {
                Menu("More", systemImage: "ellipsis") { MoreItems(machine: machine, macID: macID) }
            }
        }
    }
}
