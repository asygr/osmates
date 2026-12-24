import OSMatesMobileDomain
import OSMatesMobilePresentation
import SwiftUI

struct WatchRootView: View {
    let app: WatchAppModel
    @State private var path: [QuestionReference] = []

    var body: some View {
        NavigationStack(path: $path) {
            WatchHome(app: app)
                .navigationTitle(Text(verbatim: "OSMates"))
                .navigationDestination(for: QuestionReference.self) { WatchQuestionView(reference: $0) }
        }
        .onOpenURL { if let link = GlanceLink($0) { app.open(link) } }
        .onChange(of: app.opened, initial: true) { showOpened() }
        .onChange(of: app.isDemo) { path = [] }
        #if DEBUG
            .task { if let scene = StagedWatchScene.current { path = await scene.path(in: app) } }
        #endif
    }

    private func showOpened() {
        guard let link = app.opened else { return }
        app.opened = nil
        // Machines and questions are all in the first list.
        if case .question(let question) = link { path = [question] } else { path = [] }
    }
}

private struct WatchHome: View {
    let app: WatchAppModel

    var body: some View {
        switch (app.keyFailure, app.library.phase) {
        case (.some(let failure), _) where !app.isDemo:
            if failure == .locked {
                ContentUnavailableView(
                    "Apple Watch Is Locked", systemImage: "lock.applewatch",
                    description: Text("Unlock it, then open OSMates again."))
            } else {
                ContentUnavailableView(
                    "OSMates Can’t Use Its Keys", systemImage: "key.slash",
                    description: Text("Restart your Apple Watch, then open OSMates again."))
            }
        case (_, .loading): ProgressView()
        case (_, .unreadable):
            ContentUnavailableView(
                "Can’t Read Your Macs", systemImage: "exclamationmark.triangle",
                description: Text("Unlock your Apple Watch, then open OSMates again."))
        case (_, .empty): WatchWelcome(app: app)
        case (_, .localNetworkOff), (_, .list): WatchList(app: app)
        }
    }
}

private struct WatchWelcome: View {
    let app: WatchAppModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Label("Add a Mac", systemImage: "desktopcomputer").font(.headline)
                Text("On your iPhone, open OSMates, then Settings > Apple Watch, and turn on your Mac.")
                Button("Try the Demo") { app.startDemo() }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .scenePadding(.horizontal)
        }
    }
}

private struct WatchList: View {
    let app: WatchAppModel

    var body: some View {
        let questions = app.library.questions
        List {
            if !questions.waiting.isEmpty {
                Section("Questions") {
                    ForEach(questions.waiting, id: \.reference) { question in
                        NavigationLink(value: question.reference) { QuestionRow(question: question) }
                    }
                }
            }
            ForEach(app.library.macs) { mac in
                MacMachines(mac: mac) { await app.library.retry(mac.id) }
            }
            if app.isDemo {
                Section { Button("Leave Demo") { app.leaveDemo() } }
            }
        }
    }
}

private struct QuestionRow: View {
    let question: AgentQuestion

    var body: some View {
        VStack(alignment: .leading) {
            Text(verbatim: question.asker.name).font(.headline)
            Text(verbatim: question.title).lineLimit(3)
        }
        .privacySensitive()
        .accessibilityElement(children: .combine)
    }
}

private struct MacMachines: View {
    let mac: MacSnapshot
    let retry: () async -> Void
    @State private var isAsking = false

    private var section: MacSection { MacSection(mac, search: "") }

    var body: some View {
        Section {
            if let notice = section.notice {
                Label {
                    Text(verbatim: notice.shortText)
                } icon: {
                    Image(systemName: "wifi.exclamationmark")
                }
                Button("Try Again") {
                    isAsking = true
                    Task {
                        await retry()
                        isAsking = false
                    }
                }
                .disabled(isAsking)
            } else if mac.machines == nil {
                HStack {
                    ProgressView().fixedSize()
                    Text("Connecting…")
                }
                .accessibilityElement(children: .combine)
            }
            if let machines = mac.machines?.filter({ !$0.isTemplate }) {
                if machines.isEmpty { Text("No Machines").foregroundStyle(.secondary) }
                ForEach(machines) { WatchMachineRow(machine: $0, isStale: !mac.isCurrent) }
            }
        } header: {
            Text(verbatim: mac.mac.name).privacySensitive()
        } footer: {
            if !mac.isCurrent, let since = section.staleSince { Text(verbatim: since.lastUpdated) }
        }
    }
}

private struct WatchMachineRow: View {
    let machine: MachineSummary
    let isStale: Bool

    var body: some View {
        Label {
            VStack(alignment: .leading) {
                Text(verbatim: machine.name).privacySensitive()
                // What an agent did when the Mac was last seen says nothing about now.
                Text(verbatim: (isStale ? nil : machine.agent?.status) ?? machine.status)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .privacySensitive(machine.agent != nil)
            }
        } icon: {
            Image(systemName: machine.state.symbol)
                .foregroundStyle(machine.state.isOn && !isStale ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
        }
        .accessibilityElement(children: .combine)
    }
}
