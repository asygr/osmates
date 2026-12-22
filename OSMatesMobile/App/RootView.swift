import OSMatesMobileDomain
import OSMatesMobilePresentation
import SwiftUI

struct RootView: View {
    @Environment(AppModel.self) private var app
    @State private var navigation = Navigation()
    @SceneStorage("tab") private var savedTab = AppTab.machines
    // The Mac's ID and the machine's, both without a space.
    @SceneStorage("machine") private var savedMachine = ""

    var body: some View {
        TabView(selection: $navigation.tab) {
            Tab("Machines", systemImage: "desktopcomputer", value: AppTab.machines) { MachinesView() }
            Tab("Settings", systemImage: "gear", value: AppTab.settings) { SettingsView() }
        }
        .environment(navigation)
        .focusedSceneValue(\.navigation, navigation)
        .focusedSceneValue(\.app, app)
        .sheet(item: $navigation.adding) { model in
            AddMacView(model: model)
        }
        .onChange(of: app.isDemo) { navigation.leaveMachines() }
        .onChange(of: app.library.macIDs) { navigation.leaveMachine(ofMacsBut: app.library.macIDs) }
        .onChange(of: navigation.tab) { savedTab = navigation.tab }
        .onChange(of: navigation.machine) {
            guard !app.isDemo else { return }
            savedMachine = navigation.machine.map { "\($0.macID) \($0.machineID)" } ?? ""
        }
        .onAppear(perform: restore)
    }

    private func restore() {
        #if DEBUG
            if let scene = StagedScene.current { return scene.open(navigation, app) }
        #endif
        navigation.tab = savedTab
        let parts = savedMachine.split(separator: " ", maxSplits: 1).map(String.init)
        if parts.count == 2 { navigation.machine = MachineReference(macID: parts[0], machineID: parts[1]) }
        navigation.leaveMachine(ofMacsBut: app.library.macIDs)
    }
}
