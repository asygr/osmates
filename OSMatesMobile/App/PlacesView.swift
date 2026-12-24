import OSMatesMobilePresentation
import SwiftUI

// A tab bar in a compact width, one sidebar in a regular one.
struct PlacesView: View {
    @Environment(\.horizontalSizeClass) private var width

    var body: some View {
        if width == .compact { PlaceTabs() } else { PlaceSidebar() }
    }
}

extension AppTab {
    var title: LocalizedStringResource {
        switch self {
        case .machines: "Machines"
        case .questions: "Questions"
        case .settings: "Settings"
        }
    }

    var symbol: String {
        switch self {
        case .machines: "desktopcomputer"
        case .questions: "questionmark.bubble"
        case .settings: "gear"
        }
    }
}

extension AppModel {
    // Questions that wait for the person.
    fileprivate func count(for tab: AppTab) -> Int { tab == .questions ? library.questions.waiting.count : 0 }
}

private struct PlaceTabs: View {
    @Environment(AppModel.self) private var app
    @Environment(Navigation.self) private var navigation

    var body: some View {
        @Bindable var navigation = navigation
        TabView(selection: $navigation.tab) {
            ForEach(AppTab.allCases, id: \.self) { tab in
                Tab(tab.title, systemImage: tab.symbol, value: tab) {
                    switch tab {
                    case .machines: MachinesView()
                    case .questions: PageStack(place: .questions) { QuestionsView() }
                    case .settings: PageStack(place: .settings) { SettingsView() }
                    }
                }
                .badge(app.count(for: tab))
            }
        }
    }
}

private struct PlaceSidebar: View {
    @Environment(AppModel.self) private var app
    @Environment(Navigation.self) private var navigation
    // Automatic hides the sidebar of an upright iPad.
    @State private var columns = NavigationSplitViewVisibility.all

    var body: some View {
        @Bindable var navigation = navigation
        NavigationSplitView(columnVisibility: $columns) {
            if app.library.phase == .list {
                // The machines stand for their place.
                MachineList(selection: $navigation.sidebarRow, isSidebar: true) {
                    PlaceRows(places: AppTab.allCases.filter { $0 != .machines })
                }
            } else {
                List(selection: $navigation.sidebarRow) { PlaceRows(places: AppTab.allCases) }
                    .navigationTitle("Machines")
                    .toolbar { LeaveDemoItem() }
            }
        } detail: {
            switch navigation.tab {
            case .machines: PageStack(place: .machines) { MachinePage() }
            case .questions: PageStack(place: .questions) { QuestionsView() }
            case .settings: PageStack(place: .settings) { SettingsView() }
            }
        }
        .navigationSplitViewStyle(.balanced)
        .onChange(of: navigation.isSearching) { if navigation.isSearching { columns = .all } }
    }
}

// A place's first page and those over it.
struct PageStack<Root: View>: View {
    let place: AppTab
    @ViewBuilder let root: Root
    @Environment(AppModel.self) private var app
    @Environment(Navigation.self) private var navigation

    var body: some View {
        @Bindable var navigation = navigation
        NavigationStack(path: $navigation[pagesOf: place]) {
            root
                .navigationDestination(for: Route.self) { route in
                    switch route {
                    case .mac(let id): MacSettingsView(id: id)
                    case .screen(let machine): ScreenPage(reference: machine, place: .column).id(machine)
                    case .question(let question): QuestionPage(reference: question)
                    case .notifications: NotificationSettingsView()
                    case .about: AboutView()
                    case .licenses: LicensesView()
                    case .license(let name): LicenseView(name: name)
                    case .snapshots(let machine): SnapshotsView(machine, in: app.library)
                    case .snapshot(let machine, let id): SnapshotView(machine, id: id, in: app.library)
                    case .activity(let machine): ActivityView(machine, in: app.library)
                    case .terminal(let machine): TerminalPage(reference: machine).id(machine)
                    case .files(let machine, let place):
                        FilesView(machine, in: place, library: app.library).id(route)
                    case .machineSettings(let machine): MachineSettingsView(machine, in: app.library)
                    case .recordings(let machine): RecordingsView(machine, in: app.library)
                    case .recording(let recording, let machine):
                        RecordingView(recording, of: machine, in: app.library)
                    case .watch: if let watch = app.watch { WatchSettingsView(model: watch) }
                    }
                }
        }
    }
}

private struct PlaceRows: View {
    let places: [AppTab]
    @Environment(AppModel.self) private var app
    @Environment(Navigation.self) private var navigation

    var body: some View {
        ForEach(places, id: \.self) { place in
            let isSelected = navigation.sidebarRow == .tab(place)
            Label {
                Text(place.title)
            } icon: {
                Image(systemName: place.symbol)
                    .foregroundStyle(isSelected ? AnyShapeStyle(.primary) : AnyShapeStyle(Color.rowAccent))
            }
            .badge(app.count(for: place))
            .tag(Navigation.Row.tab(place))
        }
    }
}
