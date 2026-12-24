import OSMatesMobileDomain
import OSMatesMobilePresentation
import SwiftUI

struct MachineView: View {
    @State private var model: MachineModel
    private let library: LibraryModel

    init(_ reference: MachineReference, in library: LibraryModel) {
        self.library = library
        _model = State(initialValue: MachineModel(reference, in: library))
    }

    var body: some View {
        let section = library.mac(model.reference.macID).map { MacSection($0) }
        Group {
            switch model.page {
            case .loading: ProgressView()
            case .shown(let summary):
                Form {
                    if let section, let notice = section.notice {
                        Section { MacNoticeView(notice: notice, section: section) }
                    }
                    MachinePictureSection(reference: model.reference, summary: summary, library: library)
                    if let job = library.job(of: model.reference) {
                        JobSection(job: job, machine: summary, macID: model.reference.macID)
                    }
                    if let action = summary.mainPowerAction, action.kind != .suspend, section?.isStale == false {
                        Section {
                            ActionButton(
                                action: action, machine: summary, macID: model.reference.macID, place: .row)
                        }
                    }
                    MachineNowSection(summary: summary, isStale: section?.isStale ?? true)
                    MachineLinks(reference: model.reference, summary: summary, details: model.details)
                    MachineSystemSection(summary: summary, details: model.details)
                    MachineHardwareSection(summary: summary, details: model.details, usage: model.usage)
                    MachineSharingSection(details: model.details)
                }
                .refreshable { await read() }
            case .unreachable(let notice):
                Form {
                    if let section { Section { MacNoticeView(notice: notice, section: section) } }
                }
            case .gone:
                ContentUnavailableView(
                    "Machine Not Found", systemImage: "questionmark.square.dashed",
                    description: Text("It isn’t on this Mac anymore."))
            }
        }
        .navigationTitle(model.summary.map { Text(verbatim: $0.name) } ?? Text("Machine"))
        .navigationSubtitle(Text(verbatim: section.flatMap(\.connectingText) ?? ""))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if let summary = model.summary, section?.isStale == false {
                MachineMenus(machine: summary, macID: model.reference.macID)
            }
        }
        .focusedSceneValue(\.machine, model.reference)
        .task(id: library.mark(of: model.reference)) { await read() }
    }

    private func read() async {
        await model.read()
        if model.summary?.state.isOn == true { await library.pictures.load(model.reference) }
    }
}

private struct MachinePictureSection: View {
    let reference: MachineReference
    let summary: MachineSummary
    let library: LibraryModel
    // On an iPad a picture as wide as the page would push everything else off it.
    @ScaledMetric private var height = 320
    @Environment(\.horizontalSizeClass) private var width
    @Environment(Navigation.self) private var navigation

    var body: some View {
        if summary.state.isOn {
            Section {
                // The whole picture: a rounded corner would cut off the machine's clock and dock.
                if let picture = library.pictures.png(of: reference).flatMap(UIImage.init(data:)) {
                    Button(action: open) {
                        Image(uiImage: picture)
                            .resizable()
                            .scaledToFit()
                            .frame(maxWidth: .infinity, maxHeight: height)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Screen of “\(summary.name)”")
                    .accessibilityHint("Opens the screen")
                }
                Button("Open Screen", systemImage: "display", action: open)
            }
        }
    }

    // A phone's window is all for the picture. A wide one keeps the list beside it.
    private func open() {
        if width == .compact {
            navigation.fullScreen = reference
        } else {
            navigation[pagesOf: .machines].append(.screen(reference))
        }
    }
}

private struct MachineLinks: View {
    let reference: MachineReference
    let summary: MachineSummary
    let details: MachineDetails?
    @Environment(AppModel.self) private var app
    @Environment(TerminalShelf.self) private var shelf

    var body: some View {
        let mac = app.library.mac(reference.macID)
        Section {
            if mac?.can(.snapshots) == true {
                NavigationLink(value: Route.snapshots(reference)) {
                    LabeledContent("Snapshots") {
                        if let count = details?.snapshotCount { Text(count, format: .number) }
                    }
                }
            }
            if mac?.can(.terminal) == true, summary.action(.openTerminal) != nil {
                // Without a value a LabeledContent has no label for VoiceOver.
                if shelf.session(of: reference)?.model.phase == .open {
                    NavigationLink(value: Route.terminal(reference)) {
                        LabeledContent("Terminal") { Text("Open", comment: "A terminal") }
                    }
                } else {
                    NavigationLink("Terminal", value: Route.terminal(reference))
                }
            }
            if mac?.can(.files) == true, summary.action(.getFiles) != nil {
                NavigationLink("Files", value: Route.files(reference, MachinePlace(.home)))
            }
            NavigationLink("Activity", value: Route.activity(reference))
            if mac?.can(.recordings) == true {
                NavigationLink("Recordings", value: Route.recordings(reference))
            }
            if mac?.can(.settings) == true, summary.action(.changeSettings) != nil {
                NavigationLink("Settings", value: Route.machineSettings(reference))
            }
        }
    }
}

private struct MachineNowSection: View {
    let summary: MachineSummary
    let isStale: Bool

    var body: some View {
        Section {
            LabeledContent("Status") { MachineStatusLabel(machine: summary) }
            if let kind = summary.kind {
                LabeledContent("Kind") { Text(verbatim: kind) }
            }
            if let problem = summary.problem {
                VStack(alignment: .leading) {
                    Text(verbatim: problem.title)
                    if let detail = problem.detail {
                        Text(verbatim: detail).font(.footnote).foregroundStyle(.secondary)
                    }
                }
            }
            if let agent = summary.agent, !isStale {
                LabeledContent("Agent") { Text(verbatim: agent.status) }
            }
            if let place = summary.place {
                LabeledContent("Place") { Text(verbatim: place) }
            }
        }
    }
}

private struct MachineSystemSection: View {
    let summary: MachineSummary
    let details: MachineDetails?

    var body: some View {
        Section("System") {
            if let system = summary.systemTitle ?? summary.system.title {
                LabeledContent("Operating System") { Text(verbatim: system) }
            }
            if let version = details?.guestVersion {
                LabeledContent("Version") { Text(verbatim: version).lineLimit(2) }
            }
            if let userName = details?.userName {
                LabeledContent("Signed In") { Text(verbatim: userName).lineLimit(1) }
            }
            if summary.state.isOn, let agent = details?.guestAgent {
                LabeledContent("OSMates Agent") { Text(verbatim: agent.status) }
            }
        }
    }
}

private struct MachineHardwareSection: View {
    let summary: MachineSummary
    let details: MachineDetails?
    let usage: MachineUsage?

    var body: some View {
        Section("Hardware") {
            if let cpuCount = summary.cpuCount {
                LabeledContent("CPUs") { Text(cpuCount, format: .number) }
            }
            if let memory = summary.memoryBytes {
                LabeledContent("Memory") { Text(verbatim: Sizes.memory(memory)) }
            }
            if let disk = summary.diskBytes {
                LabeledContent("Disk") { Text(verbatim: Sizes.memory(disk)) }
            }
            if let usage {
                LabeledContent("On Your Mac") { Text(verbatim: Sizes.disk(usage.usedBytes)) }
            }
            if let snapshots = usage?.snapshotBytes {
                LabeledContent("Snapshots on Your Mac") { Text(verbatim: Sizes.disk(snapshots)) }
            }
            if let displays = details?.displays {
                ForEach(Array(displays.enumerated()), id: \.offset) { _, display in
                    LabeledContent("Display") {
                        Text(verbatim: "\(display.width) × \(display.height)")
                    }
                }
            }
            if details?.hasSecureBoot == true { LabeledContent("Secure Boot") { Text("On") } }
            if details?.hasTPM == true { LabeledContent("TPM") { Text("On") } }
            if details?.hasNestedVirtualization == true { LabeledContent("Nested Virtualization") { Text("On") } }
        }
    }
}

// What a machine uses of the Mac. Only the Mac changes it.
private struct MachineSharingSection: View {
    let details: MachineDetails?

    var body: some View {
        if let details, details.usesTheMac {
            Section("From Your Mac") {
                if details.hasCamera == true { Label("Camera", systemImage: "camera") }
                if details.hasMicrophone == true { Label("Microphone", systemImage: "microphone") }
                ForEach(Array(details.sharedFolders.enumerated()), id: \.offset) { _, folder in
                    LabeledContent {
                        if folder.isReadOnly { Text("Read Only") }
                    } label: {
                        Label {
                            Text(verbatim: folder.name)
                        } icon: {
                            Image(systemName: "folder")
                        }
                    }
                }
                ForEach(Array(details.usbDevices.enumerated()), id: \.offset) { _, name in
                    Label {
                        Text(verbatim: name)
                    } icon: {
                        Image(systemName: "cable.connector")
                    }
                }
            }
        }
    }
}

extension MachineDetails {
    fileprivate var usesTheMac: Bool {
        hasCamera == true || hasMicrophone == true || !sharedFolders.isEmpty || !usbDevices.isEmpty
    }
}
