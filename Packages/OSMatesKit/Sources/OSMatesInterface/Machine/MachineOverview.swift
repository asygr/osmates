import Foundation
import OSMatesApplication
import OSMatesDomain
import OSMatesPresentation
import SwiftUI

// A library machine led by its screen: the last screen, its name and state with what the person does next, what needs
// them, the agent that uses it and how to reach it. What it takes on this Mac, its disc and the facts that rarely
// change are the inspector's (ADR-0257).
public struct MachineOverview: View {
    private let facts: MachineOverviewFacts
    private let screen: CGImage?

    public init(_ facts: MachineOverviewFacts) {
        self.facts = facts
        screen =
            facts.entry.hasDisplay
            ? facts.thumbnail.flatMap { ThumbnailImages.shared.image(of: facts.entry.id, $0) } : nil
    }

    public var body: some View {
        ScreenLedPage(screen: screen, name: facts.entry.name) {
            MachineHeading(facts: facts)
            MachineNotices(facts: facts)
            OverviewJobs(entry: facts.entry)
            OverviewAgent(facts: facts)
            OverviewConnect(facts: facts)
        }
    }
}

// The machine's screen, at most three fifths of the height, over a column as wide, or as wide as its words need.
struct ScreenLedPage<Content: View>: View {
    let screen: CGImage?
    let name: String
    @ViewBuilder let content: () -> Content

    var body: some View {
        // Measured with onGeometryChange, the width changed the inspector's column and that the width again, until
        // AppKit stopped the app.
        GeometryReader { room in
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    if let screen {
                        Image(decorative: screen, scale: 1)
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                            .frame(maxWidth: picture(in: room.size))
                            .clipShape(.rect(corners: .concentric(minimum: 12), isUniform: true))
                            .accessibilityElement()
                            .accessibilityLabel(Text("Screen of \(name)", bundle: .module))
                            .accessibilityAddTraits(.isImage)
                            .accessibilityIdentifier("overview.screen")
                    }
                    content()
                }
                .frame(maxWidth: max(Self.narrowest, picture(in: room.size)), alignment: .leading)
                .frame(maxWidth: .infinity)
                .scenePadding()
            }
            .scrollBounceBehavior(.basedOnSize)
            .plainToolbar()
        }
    }

    private func picture(in room: CGSize) -> CGFloat {
        guard let screen, screen.height > 0 else { return Self.widest }
        return (room.height * 0.6 * CGFloat(screen.width) / CGFloat(screen.height)).rounded()
    }

    private static var narrowest: CGFloat { 560 }
    private static var widest: CGFloat { 760 }
}

extension MachineOverviewFacts {
    // The engine's placement, in its order: an action it hides while off is left out, and so is one the app cannot
    // offer, as Open in VS Code without VS Code.
    @MainActor
    func items(
        _ actions: Set<MachineAction>, offers: @MainActor (MachineAction, LibraryEntry) -> Bool
    ) -> [MachineActions.Item] {
        self.actions.items(in: .overview).joined().filter { actions.contains($0.action) && offers($0.action, entry) }
    }
}

// The machine's name and state, and what the person does next: one action prominent, at the trailing side.
struct MachineHeading: View {
    @Environment(\.libraryHandlers) private var handlers
    @Environment(\.overviewHandlers) private var overview
    let facts: MachineOverviewFacts

    var body: some View {
        let entry = facts.entry
        PageHeading(title: entry.name) {
            MachineStateLine(entry: entry)
        } detail: {
            if case .suspended(let suspension?, _) = entry.state {
                Text(verbatim: OverviewWords.saved(suspension))
                    .accessibilityIdentifier("overview.saved")
            }
        } actions: {
            let next = NextActions(facts, offers: handlers.offers)
            if next.startsFromDisk {
                Button(RecoveryAction.startFromDisk(machine: entry.name).title()) {
                    overview.recover(.startFromDisk(machine: entry.name), entry)
                }
                .disabled(!handlers.isAvailable)
                .help(String(localized: "Discard its saved memory and start it from its disk", bundle: .module))
                .accessibilityIdentifier("overview.startFromDisk")
            }
            ForEach(next.recoveries, id: \.self) { recovery in
                recover(recovery)
            }
            ForEach(next.others) { item in
                action(item)
            }
            switch next.prominent {
            case .recovery(let recovery)?:
                recover(recovery)
                    .buttonStyle(.glassProminent)
            case .action(let item)?:
                action(item)
                    .buttonStyle(.glassProminent)
            case nil:
                EmptyView()
            }
        }
    }

    private func action(_ item: MachineActions.Item) -> some View {
        MachineActionButton(item: item, entry: facts.entry)
            .disabled(item.action == .openTerminal && facts.ssh.isOpening)
    }

    private func recover(_ action: RecoveryAction) -> some View {
        Button(action.title(needsFile: facts.entry.needsInstallationFile)) {
            overview.recover(action, facts.entry)
        }
        .disabled(!handlers.isAvailable)
        .accessibilityIdentifier("overview.recover.\(action.kind.rawValue)")
    }
}

// What the heading's buttons are, the prominent one last: what a failure says to do, else the engine's next step.
struct NextActions {
    enum Prominent: Equatable {
        case recovery(RecoveryAction)
        case action(MachineActions.Item)
    }

    var startsFromDisk = false
    var recoveries: [RecoveryAction] = []
    var others: [MachineActions.Item] = []
    var prominent: Prominent?

    @MainActor
    init(_ facts: MachineOverviewFacts, offers: @MainActor (MachineAction, LibraryEntry) -> Bool) {
        let entry = facts.entry
        var seen: Set<MachineAction> = []
        others = facts.actions.items(in: .overviewHeading).joined().filter {
            offers($0.action, entry) && seen.insert($0.action).inserted
        }
        recoveries = facts.failure?.actions ?? []
        if case .suspended(_?, _) = entry.state, entry.canStart,
            !recoveries.contains(.startFromDisk(machine: entry.name))
        {
            startsFromDisk = true
        }
        // Memory osmatesd can't read never resumes; the failure offers Start From Disk.
        if case .suspended(nil, _) = entry.state {
            others.removeAll { $0.action == .resume }
        }
        // A start that failed and has another way to start leads with that one. Start stays beside one that leaves
        // something out, for once that works again.
        if let start = recoveries.firstIndex(where: { $0.kind == .start }), others.last?.action == .start {
            let recovery = recoveries.remove(at: start)
            if case .start(_, withoutNetwork: false, queue: false) = recovery {
                others.removeLast()
            }
            prominent = .recovery(recovery)
        } else if let last = others.last, Self.leads(last.action) {
            prominent = .action(others.removeLast())
        }
    }

    private static func leads(_ action: MachineAction) -> Bool {
        switch action {
        case .start, .resume, .showWindow, .openTerminal, .newFromTemplate: true
        default: false
        }
    }
}

// The system and the state, as a word with its symbol.
struct MachineStateLine: View {
    let entry: LibraryEntry

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(verbatim: entry.systemTitle ?? LibraryWords.system(entry.system))
            MachineStatusLabel(entry.status, system: entry.system)
                .accessibilityAddTraits(.isStaticText)
                .accessibilityLabel(Text("Status", bundle: .module))
                .accessibilityValue(Text(verbatim: LibraryWords.accessibilityStatus(of: entry)))
                .accessibilityIdentifier("overview.status")
        }
    }
}

// What the person needs to know or do about the machine now; nothing while it simply runs or is off.
struct MachineNotices: View {
    @Environment(\.libraryHandlers) private var handlers
    @Environment(\.overviewHandlers) private var overview
    let facts: MachineOverviewFacts

    var body: some View {
        let entry = facts.entry
        if let detail = pauseDetail {
            Notice(symbol: "pause.circle", text: detail)
        }
        if entry.condition.isShutDownUnanswered {
            Notice(
                warning: Self.warning, title: OverviewWords.didNotShutDown(entry.name),
                text: OverviewWords.didNotShutDownDetail(entry.shutDownObstacle), identifier: "overview.didNotShutDown"
            ) {
                if facts.actions.allows(.forceStop) {
                    MachineActionButton(
                        item: facts.actions.item(.forceStop), entry: entry,
                        identifier: "overview.didNotShutDown.forceStop")
                }
            }
        }
        if let failure = facts.failure {
            ExplanationView(failure)
                .accessibilityIdentifier("overview.failure")
        } else if let detail = facts.failureDetail {
            Notice(
                warning: ExplanationView.symbolName(of: .failed), text: detail.description(in: .app),
                identifier: "overview.failure")
        }
        if let wait = entry.startWait {
            Notice(symbol: "clock", text: wait.description(in: .app))
        }
        // A template never runs (ADR-0161).
        if entry.isTemplate, let words = OverviewWords.origin(entry) {
            Notice(symbol: MachineAction.makeTemplate.symbolName, text: words, identifier: "overview.template")
        }
        if entry.isOffline {
            Notice(warning: Self.warning, text: OverviewWords.offline(entry.volume), identifier: "overview.offline")
        }
        if let network = entry.shownNetwork {
            let title = MachineStatus.Overlay.network(network).title
            if network.warns, !Self.isNamed(network) {
                Notice(
                    symbol: "network.slash", title: title, text: network.description(in: .app),
                    identifier: "overview.network")
            } else {
                Notice(symbol: "network.slash", text: title, identifier: "overview.network")
            }
        }
        if let status = entry.configuration?.roamingStatus {
            OverviewRoaming(facts: facts, status: status)
        }
        if let reason = facts.keptReason {
            Notice(
                symbol: "tray.full", title: OverviewWords.kept(because: reason), text: OverviewWords.keptDetail,
                identifier: "overview.kept")
        }
        // Over the budget, Shut Down gives the memory back (ADR-0149).
        if entry.state == .running || entry.isPaused, facts.info?.memory?.isOverBudget == true {
            Notice(
                warning: Self.warning,
                text: String(
                    localized: "It passed its memory budget. Shut it down and start it again to give the memory back.",
                    bundle: .module),
                identifier: "overview.memory.over")
        }
        if entry.configuration != nil, entry.compaction == nil, facts.info?.disk?.isFragmented == true {
            fragmented
        }
        if facts.infoIsStale {
            Notice(
                warning: Self.warning, text: String(localized: "Some details may be out of date", bundle: .module),
                identifier: "overview.outOfDate"
            ) {
                Button(String(localized: "Try Again", bundle: .module)) { overview.refreshInfo() }
                    .disabled(!handlers.isAvailable)
                    .accessibilityIdentifier("overview.tryAgain")
            }
        }
    }

    private var fragmented: some View {
        Notice(
            warning: Self.warning,
            title: String(
                localized: "Its disk is in many pieces, so snapshots and clones pause it longer.", bundle: .module),
            text: facts.entry.condition.phase.isOff
                ? nil : String(localized: "Shut it down to compact the disk.", bundle: .module),
            identifier: "overview.fragmented"
        ) {
            ForEach(facts.items([.compactDisk], offers: handlers.offers)) { item in
                MachineActionButton(item: item, entry: facts.entry)
            }
        }
    }

    static let warning = "exclamationmark.triangle.fill"

    // What holds a paused machine and what it waits for; a pause of the person's needs no words.
    private var pauseDetail: String? {
        guard case .paused(let detail) = facts.entry.state, facts.entry.pauseReason != .person else { return nil }
        return MachineStatus.pausedDetail(facts.entry.pauseReason) ?? detail?.description(in: .app)
    }

    // The words of these say all there is.
    private static func isNamed(_ network: GuestNetwork) -> Bool {
        switch network {
        case .off, .detached, .restricted: true
        default: false
        }
    }
}

// Where a roaming machine is, from the pointer this Mac kept, and osmatesd's problem with it. One whose first checkpoint
// stopped, with no roam job, can stop roaming beside Roam Again: Machine Settings doesn't open for it (ADR-0260
// point 23).
struct OverviewRoaming: View {
    @Environment(\.libraryHandlers) private var handlers
    @Environment(\.overviewHandlers) private var overview
    let facts: MachineOverviewFacts
    let status: RoamingMachineStatus
    @State private var stopping: Bool?

    var body: some View {
        let isRunning = facts.entry.condition.phase.isUnderway
        if let words = OverviewWords.roaming(status, isRunning: isRunning) {
            let identifier = "overview.roaming.\(status.place.rawValue)"
            if status.place == .fork {
                Notice(warning: MachineNotices.warning, title: words.title, text: words.text, identifier: identifier) {
                    if !isRunning {
                        ForEach(facts.items([.delete], offers: handlers.offers)) { item in
                            MachineActionButton(item: item, entry: facts.entry)
                        }
                    }
                }
            } else {
                Notice(
                    symbol: MachineStatus.Phase.away(RoamingPlace(status)).symbolName, title: words.title,
                    text: words.text, identifier: identifier)
            }
        }
        if let problem = facts.roamingProblem {
            ExplanationView(
                problem, perform: { overview.recover($0, facts.entry) }, hasMore: facts.stopsRoaming
            ) {
                if facts.stopsRoaming {
                    StopRoamingButtons(
                        stopping: $stopping, isEnabled: handlers.isAvailable, identifier: "overview.roaming")
                }
            }
            .accessibilityIdentifier("overview.roaming.problem")
            .stopRoamingDialog($stopping, machine: facts.entry.name, store: status.store) {
                overview.stopRoaming(facts.entry, $0)
            }
        }
    }
}

// What osmatesd does with the machine's files now, each with its progress and Cancel (ADR-0053, ADR-0124, ADR-0159).
struct OverviewJobs: View {
    @Environment(\.overviewHandlers) private var overview
    let entry: LibraryEntry

    var body: some View {
        if let move = entry.move {
            JobProgressRow(
                title: Text("Moving to Another Volume", bundle: .module), fraction: move.fraction,
                activity: move.activity,
                cancelHelp: String(localized: "Stop moving; the machine stays where it is", bundle: .module),
                identifier: "overview.move"
            ) { overview.cancelMove(entry) }
        }
        if let export = entry.export {
            JobProgressRow(
                title: Text("Exporting the Disk", bundle: .module), fraction: export.fraction,
                activity: export.activity,
                cancelHelp: String(localized: "Stop exporting; a file the export made is removed", bundle: .module),
                identifier: "overview.export"
            ) { overview.cancelExport(entry) }
        }
        if let compaction = entry.compaction {
            JobProgressRow(
                title: Text("Compacting the Disk", bundle: .module), fraction: compaction.fraction,
                cancelHelp: String(localized: "Stop compacting; the disk stays as it was", bundle: .module),
                identifier: "overview.compaction"
            ) { overview.cancelCompaction(entry) }
        }
        if let roam = entry.roam {
            JobProgressRow(
                title: Text(verbatim: roam.title), fraction: roam.fraction, activity: roam.activity,
                cancelHelp: OverviewWords.cancelHelp(roam), identifier: "overview.roamJob"
            ) { overview.cancelRoam(entry) }
        }
    }
}

// What the job does now shows once osmatesd says it.
struct JobProgressRow: View {
    @Environment(\.libraryHandlers) private var handlers
    let title: Text
    // Nil while the job can't say how far it is.
    let fraction: Double?
    var activity: JobActivity?
    let cancelHelp: String
    let identifier: String
    let cancel: @MainActor () -> Void

    var body: some View {
        HStack(spacing: 16) {
            ProgressView(value: fraction) {
                title
                    .font(.headline)
            } currentValueLabel: {
                Text(
                    verbatim: activity?.text(in: .app).description ?? fraction.map { Formats.percent($0) } ?? "")
            }
            Button(String(localized: "Cancel", bundle: .module), action: cancel)
                .controlSize(.large)
                .disabled(!handlers.isAvailable)
                .help(cancelHelp)
                .accessibilityIdentifier("\(identifier).cancel")
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(identifier)
    }
}

// The agent that uses the machine, the person's way to take it and give it back, and the way back from its session,
// which stays after the session ends (ADR-0077 points 9 and 10, ADR-0085).
struct OverviewAgent: View {
    @Environment(\.libraryHandlers) private var handlers
    let facts: MachineOverviewFacts

    var body: some View {
        // The listing knows who uses the machine before osmatesd answers for it alone, or without that answer.
        let lease = facts.info?.control
        let control = lease.map(ControlSummary.init) ?? facts.entry.control
        let snapshot = facts.info?.sessionSnapshot
        if control != nil || snapshot != nil {
            PageSection(String(localized: "Agent", bundle: .module)) {
                Notice(
                    symbol: "cursorarrow.rays", title: control.map(OverviewWords.agent),
                    text: lease.map(detail) ?? snapshot.map(OverviewWords.session), identifier: "overview.agent"
                ) {
                    buttons
                }
            }
        }
    }

    // Take Control or Resume Agent alone shows; what ends or undoes the session is in the menu.
    @ViewBuilder private var buttons: some View {
        let control = facts.items([.takeControl, .resumeAgent], offers: handlers.offers)
        ForEach(control) { item in
            MachineActionButton(item: item, entry: facts.entry)
        }
        let more = facts.items([.endAgentSession, .undoAgentSession, .showActivity], offers: handlers.offers)
        if !more.isEmpty {
            Menu(String(localized: "More", bundle: .module)) {
                ForEach(more) { item in
                    MachineActionButton(item: item, entry: facts.entry)
                }
            }
            .fixedSize()
            .accessibilityIdentifier("overview.agentMore")
        }
    }

    // A machine that records agents' sessions says so while one uses it (ADR-0101).
    private func detail(_ lease: MachineLease) -> String {
        let detail = OverviewWords.agentSince(lease)
        return isRecorded ? String(localized: "\(detail), recorded", bundle: .module) : detail
    }

    private var isRecorded: Bool {
        switch facts.entry.configuration?.recording {
        case .on?, .video?, .trajectory?: true
        case .off?, nil: false
        }
    }
}
