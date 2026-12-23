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
        case .settings: "Settings"
        }
    }

    var symbol: String {
        switch self {
        case .machines: "desktopcomputer"
        case .settings: "gear"
        }
    }
}

private struct PlaceTabs: View {
    @Environment(Navigation.self) private var navigation

    var body: some View {
        @Bindable var navigation = navigation
        TabView(selection: $navigation.tab) {
            ForEach(AppTab.allCases, id: \.self) { tab in
                Tab(tab.title, systemImage: tab.symbol, value: tab) {
                    switch tab {
                    case .machines: MachinesView()
                    case .settings: PageStack(place: .settings) { SettingsView() }
                    }
                }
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
                    case .about: AboutView()
                    case .licenses: LicensesView()
                    case .license(let name): LicenseView(name: name)
                    case .snapshots(let machine): SnapshotsView(machine, in: app.library)
                    case .snapshot(let machine, let id): SnapshotView(machine, id: id, in: app.library)
                    case .activity(let machine): ActivityView(machine, in: app.library)
                    case .machineSettings(let machine): MachineSettingsView(machine, in: app.library)
                    }
                }
        }
    }
}

private struct PlaceRows: View {
    let places: [AppTab]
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
            .tag(Navigation.Row.tab(place))
        }
    }
}
