import OSMatesMobileDomain
import OSMatesMobilePresentation
import Observation
import SwiftUI

enum AppTab: String, Hashable { case machines, settings }

// Where one window is.
@Observable
final class Navigation {
    var tab = AppTab.machines
    var machine: MachineReference?
    var settings: [SettingsRoute] = []
    var search = ""
    var isSearching = false
    var adding: AddMacModel?

    func leaveMachines() {
        machine = nil
        search = ""
    }

    // The page of a machine goes with its Mac.
    func leaveMachine(ofMacsBut macIDs: Set<String>?) {
        if let macIDs, let machine, !macIDs.contains(machine.macID) { self.machine = nil }
    }
}

enum SettingsRoute: Hashable {
    case mac(String)
    case about
    case licenses
    case license(String)
}

extension FocusedValues {
    @Entry var navigation: Navigation?
    @Entry var app: AppModel?
}

// An iPad's menu bar and the keyboard shortcuts it lists.
struct AppCommands: Commands {
    @FocusedValue(\.navigation) private var navigation
    @FocusedValue(\.app) private var app

    var body: some Commands {
        CommandGroup(after: .newItem) {
            Button("Add a Mac…", systemImage: "plus") {
                guard let app else { return }
                navigation?.adding = app.addMac()
            }
            .keyboardShortcut("n", modifiers: [.command, .shift])
            .disabled(navigation == nil || app == nil || navigation?.adding != nil)
        }
        CommandGroup(before: .toolbar) {
            Button("Machines", systemImage: "desktopcomputer") { navigation?.tab = .machines }
                .keyboardShortcut("1")
                .disabled(navigation == nil)
            Button("Settings", systemImage: "gear") { navigation?.tab = .settings }
                .keyboardShortcut("2")
                .disabled(navigation == nil)
            Button("Try Again", systemImage: "arrow.clockwise") {
                guard let library = app?.library else { return }
                Task { await library.retryAll() }
            }
            .keyboardShortcut("r")
            .disabled(app == nil)
        }
        CommandGroup(after: .textEditing) {
            Button("Find Machines", systemImage: "magnifyingglass") {
                navigation?.tab = .machines
                navigation?.isSearching = true
            }
            .keyboardShortcut("f")
            .disabled(app?.library.phase != .list)
        }
    }
}
