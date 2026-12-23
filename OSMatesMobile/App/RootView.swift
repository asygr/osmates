import OSMatesMobilePresentation
import SwiftUI

struct RootView: View {
    @Environment(AppModel.self) private var app
    @State private var navigation = Navigation()
    @SceneStorage("tab") private var savedTab = AppTab.machines
    @SceneStorage("machine") private var savedMachine = ""

    var body: some View {
        PlacesView()
            .environment(navigation)
            .focusedSceneValue(\.navigation, navigation)
            .focusedSceneValue(\.app, app)
            .sheet(item: $navigation.adding) { model in
                AddMacView(model: model)
            }
            .fullScreenCover(item: $navigation.fullScreen) { machine in
                NavigationStack { ScreenPage(reference: machine, place: .cover) }
                    .environment(navigation)
            }
            .onChange(of: app.isDemo) { navigation.leaveMacs() }
            .onChange(of: app.library.macIDs) { navigation.leaveMachine(ofMacsBut: app.library.macIDs) }
            .onChange(of: navigation.tab) { savedTab = navigation.tab }
            .onChange(of: navigation.machine) {
                guard !app.isDemo else { return }
                savedMachine = navigation.savedMachine
            }
            .onAppear(perform: restore)
    }

    private func restore() {
        #if DEBUG
            if let scene = StagedScene.current { return scene.open(navigation, app) }
        #endif
        navigation.tab = savedTab
        navigation.savedMachine = savedMachine
        navigation.leaveMachine(ofMacsBut: app.library.macIDs)
    }
}
