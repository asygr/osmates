import AppKit
import OSMatesApplication
import OSMatesDomain
import OSMatesPresentation
import SwiftUI

// Agents' recorded sessions, newest first; one opens pushed on the list, which the system's back button returns to
// (ADR-0107 point 10).
public struct RecordingsView: View {
    @Environment(RecordingsModel.self) private var model

    public init() {}

    public var body: some View {
        @Bindable var model = model
        NavigationStack(path: $model.path) {
            RecordingsList()
                .navigationDestination(for: RecordingsModel.Opened.self) { opened in
                    RecordingView(opened: opened)
                        .id(opened)
                }
        }
        .task { await model.load() }
        .alert(
            exportTitle, isPresented: Binding(get: { model.exported != nil }, set: { if !$0 { model.exported = nil } })
        ) {
            Button(role: .cancel) {
            } label: {
                Text("OK", bundle: .module)
            }
            .keyboardShortcut(.defaultAction)
            if let folder = model.exported?.folder {
                Button {
                    NSWorkspace.shared.activateFileViewerSelecting([folder])
                } label: {
                    Text("Show in Finder", bundle: .module)
                }
            }
        } message: {
            Text(verbatim: exportMessage)
        }
        .alert(
            isPresented: Binding(get: { model.failure != nil }, set: { if !$0 { model.failure = nil } }),
            error: model.failure.map {
                RecoverableFailure(
                    title: String(localized: "\($0.recording.description) was not exported", bundle: .module),
                    error: $0.error, performing: [])
            }
        ) { _ in
            Button(role: .cancel) {
            } label: {
                Text("OK", bundle: .module)
            }
            .keyboardShortcut(.defaultAction)
        } message: { failure in
            Text(verbatim: failure.shownSuggestion)
        }
    }

    // One Export… for the list and a recording: a new folder from the save panel, which the export writes into as
    // `osmates recordings export` does.
    @MainActor
    static func export(_ id: RecordingID, with model: RecordingsModel) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = id.description
        panel.canCreateDirectories = true
        panel.message = String(
            localized: "The trajectory, its images, trees, casts and videos go into a new folder.", bundle: .module)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task { await model.export(id, to: url) }
    }

    private var exportTitle: String {
        guard let exported = model.exported else { return "" }
        return exported.problems.isEmpty
            ? String(localized: "Exported \(exported.recording.description)", bundle: .module)
            : String(localized: "Exported \(exported.recording.description) with problems", bundle: .module)
    }

    private var exportMessage: String {
        guard let exported = model.exported else { return "" }
        let folder = GuestText.escaped(
            (exported.folder.path(percentEncoded: false) as NSString).abbreviatingWithTildeInPath)
        var lines = [
            String(localized: "\(exported.steps) steps and \(exported.files) files are in \(folder).", bundle: .module)
        ]
        lines += exported.problems
        lines += exported.notes
        return lines.joined(separator: "\n")
    }
}

struct RecordingsList: View {
    @Environment(RecordingsModel.self) private var model

    var body: some View {
        Group {
            if let problem = model.problem, !model.isLoaded || model.visible.isEmpty {
                RecordingsProblem(problem: problem) { await model.load() }
            } else if model.isLoaded, model.visible.isEmpty {
                if !model.recordings.isEmpty, !model.search.isEmpty {
                    ContentUnavailableView.search(text: model.search)
                } else {
                    RecordingsEmpty()
                }
            } else {
                grid
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .plainToolbar()
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                RecordingsMachinePicker()
                RecordingsSortMenu()
            }
        }
    }

    private var grid: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                if let problem = model.problem {
                    Notice(
                        warning: "exclamationmark.triangle.fill", text: Explanation(problem).shown.description
                    ) {
                        Button(String(localized: "Try Again", bundle: .module)) { Task { await model.load() } }
                    }
                }
                LazyVGrid(
                    columns: [GridItem(.adaptive(minimum: 240, maximum: 420), spacing: 24, alignment: .top)],
                    alignment: .leading, spacing: 24
                ) {
                    ForEach(model.visible) { summary in
                        RecordingCard(summary: summary)
                    }
                }
                .accessibilityElement(children: .contain)
                .accessibilityLabel(LibraryWords.title(of: .recordings) ?? "")
                .accessibilityIdentifier("agents.recordings.list")
            }
            .scenePadding()
        }
    }
}

// What was on the machine's screen, whose machine it is, and which agent, how long and when. A click opens it.
private struct RecordingCard: View {
    let summary: RecordingSummary
    @Environment(RecordingsModel.self) private var model
    @Environment(AccountModel.self) private var account: AccountModel?
    @Environment(\.agentsHandlers) private var handlers
    @State private var poster: CGImage?

    var body: some View {
        Button(action: open) {
            VStack(alignment: .leading, spacing: 8) {
                picture
                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: summary.name)
                        .font(.headline)
                    Text(verbatim: RecordingWords.line(of: summary))
                        .foregroundStyle(.secondary)
                }
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .help(RecordingWords.detail(of: summary))
        .contextMenu {
            Button(String(localized: "Open", bundle: .module), action: open)
            Button(String(localized: "Export…", bundle: .module)) { RecordingsView.export(summary.id, with: model) }
                .disabled(account?.requirement(for: .recordingExport, isOn: false) != nil)
            Button(String(localized: "Show in Finder", bundle: .module)) {
                NSWorkspace.shared.activateFileViewerSelecting([summary.folder])
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction(.default, open)
        .accessibilityLabel(Text(verbatim: summary.name))
        .accessibilityValue(
            Text(verbatim: "\(RecordingWords.line(of: summary)), \(RecordingWords.detail(of: summary))")
        )
        .accessibilityIdentifier("agents.recordings.card")
        .task(id: summary.closed) { await loadPoster() }
    }

    private var picture: some View {
        Rectangle()
            .fill(.quaternary)
            .aspectRatio(16 / 10, contentMode: .fit)
            .overlay {
                if let poster {
                    Image(decorative: poster, scale: 1)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                } else {
                    Image(systemName: "record.circle")
                        .font(.largeTitle)
                        .foregroundStyle(.secondary)
                }
            }
            .clipShape(.rect(corners: .concentric(minimum: 10), isUniform: true))
    }

    private func open() {
        model.path = [RecordingsModel.Opened(id: summary.id)]
    }

    private func loadPoster() async {
        if let kept = RecordingPosters.shared.image(of: summary) {
            poster = kept
            return
        }
        guard let read = await handlers.recording(summary.id)?.poster() else { return }
        let decode = handlers.screenImage
        poster = await Task.detached { decode(read.data, read.width, read.height)?.poster }.value
        if let poster {
            RecordingPosters.shared.keep(poster, of: summary)
        }
    }
}

// Pictures already read, so that scrolling back shows them at once; an open recording's changes as it grows.
@MainActor
private final class RecordingPosters {
    static let shared = RecordingPosters()

    private let cache = NSCache<NSString, CGImage>()

    func image(of summary: RecordingSummary) -> CGImage? {
        cache.object(forKey: summary.id.description as NSString)
    }

    func keep(_ image: CGImage, of summary: RecordingSummary) {
        guard !summary.isOpen else { return }
        cache.setObject(image, forKey: summary.id.description as NSString)
    }
}

extension CGImage {
    // No larger than a card shows it on a Retina display.
    fileprivate var poster: CGImage? {
        let scale = min(840 / Double(max(width, 1)), 1)
        let size = CGSize(width: (Double(width) * scale).rounded(), height: (Double(height) * scale).rounded())
        guard scale < 1,
            let context = CGContext(
                data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { return self }
        context.interpolationQuality = .high
        context.draw(self, in: CGRect(origin: .zero, size: size))
        return context.makeImage()
    }
}

private struct RecordingsSortMenu: View {
    @Environment(RecordingsModel.self) private var model

    var body: some View {
        @Bindable var model = model
        Menu {
            Picker(String(localized: "Sort By", bundle: .module), selection: $model.sortKey) {
                ForEach(RecordingsModel.SortKey.allCases, id: \.self) { key in
                    Text(verbatim: RecordingWords.title(of: key)).tag(key)
                }
            }
            .pickerStyle(.inline)
            Picker(String(localized: "Order", bundle: .module), selection: $model.sortsAscending) {
                Text("Ascending", bundle: .module).tag(true)
                Text("Descending", bundle: .module).tag(false)
            }
            .pickerStyle(.inline)
            .labelsHidden()
        } label: {
            Label(String(localized: "Sort", bundle: .module), systemImage: "arrow.up.arrow.down")
        }
        .help(String(localized: "Choose the order of the recordings", bundle: .module))
        .accessibilityIdentifier("agents.recordings.sort")
    }
}

// Recording is a machine's setting: Settings > Agents > Record Agent Sessions (ADR-0101).
private struct RecordingsEmpty: View {
    @Environment(RecordingsModel.self) private var model
    @Environment(\.agentsHandlers) private var handlers

    var body: some View {
        MessagePage(
            symbol: "record.circle", title: String(localized: "No Recordings", bundle: .module),
            text: String(localized: "Turn on Record Agent Sessions in a machine’s settings.", bundle: .module)
        ) {
            if let machine = model.machine, handlers.machines.contains(where: { $0.id == machine }) {
                Button(openSettings) { handlers.openSettings(machine) }
            } else if !handlers.machines.isEmpty {
                Menu(openSettings) {
                    ForEach(handlers.machines, id: \.id) { machine in
                        Button(machine.name) { handlers.openSettings(machine.id) }
                    }
                }
                .fixedSize()
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("agents.recordings.empty")
    }

    private var openSettings: String { String(localized: "Open Machine Settings…", bundle: .module) }
}

private struct RecordingsProblem: View {
    let problem: any Error
    let retry: () async -> Void

    var body: some View {
        let explanation = Explanation(problem).shown
        MessagePage(
            symbol: "exclamationmark.triangle", title: String(localized: "Recordings Can’t Be Read", bundle: .module),
            text: [explanation.problem.description, explanation.suggestion].compactMap(\.self).joined(separator: " ")
        ) {
            Button(String(localized: "Try Again", bundle: .module)) { Task { await retry() } }
                .buttonStyle(.glassProminent)
        }
    }
}

struct RecordingsMachinePicker: View {
    @Environment(RecordingsModel.self) private var model

    var body: some View {
        @Bindable var model = model
        Picker(selection: $model.machine) {
            Text(verbatim: MachineFilterWords.allMachines).tag(VirtualMachineID?.none)
            ForEach(model.machines, id: \.id) { machine in
                Text(verbatim: machine.name).tag(VirtualMachineID?.some(machine.id))
            }
        } label: {
            Label(MachineFilterWords.machine, systemImage: "desktopcomputer")
        }
        .help(String(localized: "Show one machine’s recordings", bundle: .module))
        .accessibilityIdentifier("agents.recordings.machine")
    }
}
