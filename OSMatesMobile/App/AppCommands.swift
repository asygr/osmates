import OSMatesMobilePresentation
import SwiftUI

extension FocusedValues {
    @Entry var navigation: Navigation?
    @Entry var app: AppModel?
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
        CommandMenu("Machine") { ScreenCommands(controls: screen) }
    }
}
