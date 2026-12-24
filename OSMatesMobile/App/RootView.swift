import OSMatesMobileDomain
import OSMatesMobilePresentation
import SwiftUI

struct RootView: View {
    private let app: AppModel
    @State private var navigation = Navigation()
    @State private var actions: ActionModel
    @State private var terminals = TerminalShelf()
    @Environment(\.scenePhase) private var scenePhase
    @SceneStorage("tab") private var savedTab = AppTab.machines
    @SceneStorage("machine") private var savedMachine = ""

    init(app: AppModel) {
        self.app = app
        _actions = State(initialValue: ActionModel(app))
    }

    var body: some View {
        PlacesView()
            .machineSheets(navigation, app)
            .orders(actions)
            .environment(navigation)
            .environment(actions)
            .environment(terminals)
            .focusedSceneValue(\.actions, actions)
            .focusedSceneValue(\.navigation, navigation)
            .focusedSceneValue(\.app, app)
            .sheet(item: $navigation.adding) { model in
                AddMacView(model: model)
            }
            .fullScreenCover(item: $navigation.fullScreen) { machine in
                NavigationStack { ScreenPage(reference: machine, place: .cover) }
                    .environment(navigation)
            }
            .onChange(of: app.isDemo) {
                navigation.leaveMacs()
                terminals.closeAll()
            }
            .onChange(of: app.library.macIDs) {
                navigation.leaveMachine(ofMacsBut: app.library.macIDs)
                terminals.close(ofMacsBut: app.library.macIDs)
            }
            .onChange(of: navigation.tab) { savedTab = navigation.tab }
            .onChange(of: navigation.machine) {
                guard !app.isDemo else { return }
                savedMachine = navigation.savedMachine
            }
            .onAppear(perform: restore)
            .onOpenURL { if let link = GlanceLink($0) { app.open(link) } }
            .onChange(of: app.opened) { showOpened() }
            .onChange(of: scenePhase, initial: true) { showOpened() }
            .onChange(of: app.own.questions.wantsNotifications, initial: true) {
                if app.own.questions.wantsNotifications { UIApplication.shared.registerForRemoteNotifications() }
            }
    }

    // In the window the person looks at.
    private func showOpened() {
        guard scenePhase == .active, let opened = app.opened else { return }
        app.opened = nil
        navigation.open(opened)
    }

    private func restore() {
        #if DEBUG
            if let scene = StagedScene.current { return scene.open(navigation, app, actions) }
        #endif
        navigation.tab = savedTab
        navigation.savedMachine = savedMachine
        navigation.leaveMachine(ofMacsBut: app.library.macIDs)
    }
}
