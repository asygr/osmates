import OSMatesMobileDomain
import OSMatesMobilePresentation
import SwiftUI

extension FocusedValues {
    @Entry var navigation: Navigation?
    @Entry var app: AppModel?
    @Entry var actions: ActionModel?
    // The one whose page is in front.
    @Entry var machine: MachineReference?
}

// An iPad's menu bar and the keyboard shortcuts it lists.
struct AppCommands: Commands {
    @FocusedValue(\.navigation) private var navigation
    @FocusedValue(\.app) private var app
    @FocusedValue(\.screen) private var screen

    // A shortcut the person presses is the machine's while they control it.
    private var isInMachine: Bool { screen?.model.isInControl == true }

    var body: some Commands {
        CommandGroup(after: .newItem) {
            Button("New Machine…", systemImage: "desktopcomputer") {
                navigation?.creating = app?.newMachine(beside: navigation?.machine)
            }
            .keyboardShortcut("n")
            .disabled(navigation == nil || app?.canMakeMachine != true || navigation?.creating != nil || isInMachine)
            Button("Add a Mac…", systemImage: "plus") {
                guard let app else { return }
                navigation?.adding = app.addMac()
            }
            .keyboardShortcut("n", modifiers: [.command, .shift])
            .disabled(navigation == nil || app == nil || navigation?.adding != nil || isInMachine)
        }
        CommandGroup(before: .toolbar) {
            ForEach(Array(AppTab.allCases.enumerated()), id: \.element) { index, tab in
                Button(tab.title, systemImage: tab.symbol) { navigation?.tab = tab }
                    .keyboardShortcut(KeyEquivalent(Character("\(index + 1)")))
                    .disabled(navigation == nil || isInMachine)
            }
            Button("Try Again", systemImage: "arrow.clockwise") {
                guard let library = app?.library else { return }
                Task { await library.retryAll() }
            }
            .keyboardShortcut("r")
            .disabled(app == nil || isInMachine)
        }
        CommandGroup(after: .textEditing) {
            Button("Find Machines", systemImage: "magnifyingglass") {
                navigation?.tab = .machines
                navigation?.isSearching = true
            }
            .keyboardShortcut("f")
            .disabled(app?.library.phase != .list || isInMachine)
        }
        MachineCommands()
    }
}

private struct MachineCommands: Commands {
    @FocusedValue(\.navigation) private var navigation
    @FocusedValue(\.app) private var app
    @FocusedValue(\.actions) private var actions
    @FocusedValue(\.machine) private var reference
    @FocusedValue(\.screen) private var screen

    var body: some Commands {
        CommandMenu("Machine") {
            if let navigation, let app, let actions, let reference, let machine = app.library.machine(reference),
                app.library.mac(reference.macID)?.isCurrent == true
            {
                PowerItems(machine: machine, macID: reference.macID)
                    .environment(navigation)
                    .environment(app)
                    .environment(actions)
                Divider()
                MoreItems(machine: machine, macID: reference.macID)
                    .environment(navigation)
                    .environment(app)
                    .environment(actions)
            } else {
                Button("No Machine Selected") {}.disabled(true)
            }
            Divider()
            ScreenCommands(controls: screen)
        }
    }
}
