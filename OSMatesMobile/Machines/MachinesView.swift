import OSMatesMobileDomain
import OSMatesMobilePresentation
import SwiftUI

// The Machines tab.
struct MachinesView: View {
    @Environment(AppModel.self) private var app
    @Environment(Navigation.self) private var navigation

    var body: some View {
        @Bindable var navigation = navigation
        if app.library.phase == .list {
            NavigationSplitView {
                MachineList(selection: $navigation.listRow) {}
            } detail: {
                PageStack(place: .machines) { MachinePage() }
            }
        } else {
            NavigationStack {
                NoMachinesView(phase: app.library.phase)
                    .navigationTitle("Machines")
                    .toolbar { LeaveDemoItem() }
            }
        }
    }
}

struct LeaveDemoItem: ToolbarContent {
    @Environment(AppModel.self) private var app

    var body: some ToolbarContent {
        if app.isDemo {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Leave Demo", systemImage: "rectangle.portrait.and.arrow.right") { app.leaveDemo() }
            }
        }
    }
}

// The chosen machine, or why there is none.
struct MachinePage: View {
    @Environment(AppModel.self) private var app
    @Environment(Navigation.self) private var navigation

    var body: some View {
        if app.library.phase != .list {
            NoMachinesView(phase: app.library.phase)
        } else if let machine = navigation.machine {
            MachineView(machine, in: app.library).id(machine)
        } else {
            ContentUnavailableView("Select a Machine", systemImage: "desktopcomputer")
        }
    }
}

struct MachineList<Places: View>: View {
    @Binding var selection: Navigation.Row?
    // Rows above the machines, which a search leaves out.
    @ViewBuilder let places: Places
    @Environment(AppModel.self) private var app
    @Environment(Navigation.self) private var navigation

    var body: some View {
        @Bindable var navigation = navigation
        let sections = app.library.sections(matching: navigation.search)
        List(selection: $selection) {
            if navigation.search.isEmpty { places }
            ForEach(sections) { section in
                Section {
                    MacSectionRows(section: section)
                } header: {
                    MacHeader(section: section)
                }
            }
        }
        .overlay {
            if sections.isEmpty { ContentUnavailableView.search(text: navigation.search) }
        }
        .searchable(
            text: $navigation.search, isPresented: $navigation.isSearching,
            placement: .navigationBarDrawer(displayMode: .always), prompt: "Find Machines"
        )
        .refreshable { await app.library.retryAll() }
        .navigationTitle("Machines")
        .toolbar { LeaveDemoItem() }
    }
}

private struct MacHeader: View {
    let section: MacSection

    var body: some View {
        VStack(alignment: .leading) {
            HStack {
                Text(verbatim: section.name)
                if section.isConnecting {
                    ProgressView()
                        .controlSize(.small)
                        .accessibilityLabel("Connecting")
                }
            }
            if let text = section.connectingText {
                Text(verbatim: text).font(.footnote)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}

private struct MacSectionRows: View {
    let section: MacSection

    var body: some View {
        if let notice = section.notice { MacNoticeView(notice: notice, section: section) }
        if let machines = section.machines {
            if machines.isEmpty {
                Text("No Machines").foregroundStyle(.secondary)
            } else {
                ForEach(machines) { machine in
                    let reference = MachineReference(macID: section.id, machineID: machine.id)
                    MachineRow(machine: machine, reference: reference, isStale: section.isStale)
                        .tag(Navigation.Row.machine(reference))
                }
            }
        } else if section.notice == nil {
            ForEach(0..<3, id: \.self) { _ in
                MachineRow(machine: .placeholder, reference: nil, isStale: false)
                    .redacted(reason: .placeholder)
            }
            .selectionDisabled()
            .accessibilityHidden(true)
        }
    }
}

extension MachineSummary {
    fileprivate static let placeholder = MachineSummary(id: "", name: "Placeholder", state: .running)
}

private struct NoMachinesView: View {
    let phase: LibraryModel.Phase
    @Environment(AppModel.self) private var app
    @Environment(Navigation.self) private var navigation
    @Environment(\.openURL) private var openURL

    var body: some View {
        switch phase {
        case .loading, .list: ProgressView()
        case .empty:
            ContentUnavailableView {
                Label("Add Your Mac", systemImage: "desktopcomputer")
            } description: {
                Text("See the virtual machines that OSMates runs on your Mac.")
            } actions: {
                Button("Add a Mac…") { navigation.adding = app.addMac() }
                    .buttonStyle(.borderedProminent)
                Button("Try the Demo") { app.startDemo() }
                ShareLink("Get OSMates for Mac", item: Links.osmates)
            }
            .pageActions()
        case .localNetworkOff:
            ContentUnavailableView {
                Label("Local Network Is Off", systemImage: "network.slash")
            } description: {
                Text("OSMates needs it to reach your Mac at home.")
            } actions: {
                Button("Open Settings") {
                    if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                }
                .buttonStyle(.borderedProminent)
                Button("Try Again") { Task { await app.library.retryAll() } }
            }
            .pageActions()
        case .unreadable:
            ContentUnavailableView {
                Label("Can’t Read Your Macs", systemImage: "exclamationmark.triangle")
            } description: {
                Text("The list of your Macs on this \(Device.name) can’t be read.")
            } actions: {
                Button("Try Again") { Task { await app.library.retryAll() } }
            }
            .pageActions()
        }
    }
}
