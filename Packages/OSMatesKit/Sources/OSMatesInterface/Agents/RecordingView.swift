import AppKit
import OSMatesApplication
import OSMatesDomain
import OSMatesPresentation
import SwiftUI

// A recording pushed on Recordings, played step by step: the step's screen, video or output over the controls that move
// between steps, and the steps at the trailing side. Quick Look's copies go when it closes (ADR-0107 points 10 and 13,
// ADR-0259).
public struct RecordingView: View {
    // The temporary folder is the person's, which other apps share.
    public static let quickLookFolder = URL.temporaryDirectory.appending(
        path: Bundle.main.bundleIdentifier ?? "com.osmates.OSMates", directoryHint: .isDirectory
    ).appending(path: "Recording Screens", directoryHint: .isDirectory)

    let opened: RecordingsModel.Opened
    @Environment(RecordingsModel.self) private var recordings
    @Environment(AccountModel.self) private var account: AccountModel?
    @Environment(\.agentsHandlers) private var handlers
    @State private var model: RecordingModel?
    @State private var selection: RecordingModel.Step.ID?
    // What the person chose to see last, which every step that has it shows.
    @State private var media: RecordingMedia?
    @State private var showsInfo = false

    public init(opened: RecordingsModel.Opened) {
        self.opened = opened
    }

    public var body: some View {
        Group {
            if let model {
                if let problem = model.problem, model.export == nil {
                    MessagePage(
                        symbol: "exclamationmark.triangle",
                        title: String(localized: "The Recording Can’t Be Read", bundle: .module),
                        text: Explanation(problem).shown.description
                    ) {
                        Button(String(localized: "Try Again", bundle: .module)) { Task { await model.load() } }
                            .buttonStyle(.glassProminent)
                    }
                } else if model.export == nil {
                    ProgressView {
                        Text("Reading the recording…", bundle: .module)
                    }
                } else {
                    content(model)
                }
            } else {
                ProgressView()
                    .accessibilityLabel(Text("Loading the Recording", bundle: .module))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .plainToolbar()
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    showsInfo.toggle()
                } label: {
                    Label(String(localized: "Info", bundle: .module), systemImage: "info.circle")
                }
                .disabled(model?.export == nil)
                .help(String(localized: "Show which machine, agent and session it recorded", bundle: .module))
                .accessibilityIdentifier("agents.recording.info")
                .popover(isPresented: $showsInfo, arrowEdge: .bottom) {
                    if let model {
                        RecordingInfo(model: model)
                    }
                }
            }
            ToolbarItem(placement: .primaryAction) {
                Button {
                    RecordingsView.export(opened.id, with: recordings)
                } label: {
                    Label {
                        Text("Export…", bundle: .module)
                    } icon: {
                        Image(systemName: "square.and.arrow.up")
                    }
                }
                .disabled(exportRequirement != nil)
                .help(
                    exportRequirement == nil
                        ? String(localized: "Save the recording as a folder others can read", bundle: .module)
                        : EditionWords.requires(.recordingExport)
                )
                .accessibilityIdentifier("agents.recording.export")
            }
        }
        .task(id: opened) {
            guard let model = handlers.recording(opened.id) else { return }
            self.model = model
            await model.load()
            selection =
                opened.step.flatMap { step in model.steps.first { $0.id == step }?.id }
                ?? model.steps.first { !$0.isSystem }?.id ?? model.steps.first?.id
        }
        .onDisappear { model?.close() }
        .task { await account?.refresh() }
    }

    // Viewing is in every edition; the export is Pro's (ADR-0164 point 12).
    private var exportRequirement: EditionRequirement? {
        account?.requirement(for: .recordingExport, isOn: false)
    }

    private func content(_ model: RecordingModel) -> some View {
        HStack(alignment: .top, spacing: 20) {
            VStack(alignment: .leading, spacing: 16) {
                RecordingNotices(model: model)
                if let step = model.steps.first(where: { $0.id == selection }) {
                    StepPane(model: model, step: step, media: shown(of: step))
                        .id(step.id)
                    RecordingControls(steps: model.steps, selection: $selection)
                    StepHeading(
                        model: model, step: step,
                        media: Binding {
                            shown(of: step)
                        } set: {
                            media = $0
                        })
                } else {
                    ContentUnavailableView {
                        Label(String(localized: "No Step Selected", bundle: .module), systemImage: "list.number")
                    }
                }
            }
            .frame(minWidth: 320, maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            RecordingSteps(model: model, selection: $selection)
                .frame(minWidth: 200, idealWidth: 240, maxWidth: 280)
        }
        .scenePadding()
    }

    private func shown(of step: RecordingModel.Step) -> RecordingMedia? {
        media.flatMap { step.media.contains($0) ? $0 : nil } ?? step.media.first
    }
}

// What is missing from the recording, and that it still grows.
private struct RecordingNotices: View {
    let model: RecordingModel

    var body: some View {
        ForEach(model.export?.problems ?? [], id: \.self) { problem in
            Notice(warning: "exclamationmark.triangle.fill", text: problem)
        }
        if model.isOpen {
            Notice(symbol: "record.circle", text: RecordingWords.reason(nil)) {
                Button(String(localized: "Reload", bundle: .module)) { Task { await model.load() } }
                    .help(String(localized: "Read the steps recorded since it opened", bundle: .module))
            }
        }
    }
}

// Previous, next and a slider over the steps, which the list's selection follows.
private struct RecordingControls: View {
    let steps: [RecordingModel.Step]
    @Binding var selection: RecordingModel.Step.ID?

    private var index: Int {
        steps.firstIndex { $0.id == selection } ?? 0
    }

    var body: some View {
        HStack(spacing: 12) {
            Group {
                Button {
                    select(index - 1)
                } label: {
                    Label(String(localized: "Previous Step", bundle: .module), systemImage: "backward.frame.fill")
                }
                .disabled(index == 0)
                .accessibilityIdentifier("agents.recording.previous")
                Button {
                    select(index + 1)
                } label: {
                    Label(String(localized: "Next Step", bundle: .module), systemImage: "forward.frame.fill")
                }
                .disabled(index >= steps.count - 1)
                .accessibilityIdentifier("agents.recording.next")
            }
            .labelStyle(.iconOnly)
            if steps.count > 1 {
                Slider(
                    value: Binding {
                        Double(index)
                    } set: {
                        select(Int($0.rounded()))
                    },
                    in: 0...Double(steps.count - 1)
                ) {
                    Text("Step", bundle: .module)
                }
                .labelsHidden()
                .accessibilityValue(Text(verbatim: position))
                .accessibilityIdentifier("agents.recording.slider")
            }
            Text(verbatim: position)
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .fixedSize()
        }
        .controlSize(.large)
    }

    private var position: String {
        String(localized: "Step \(index + 1) of \(steps.count)", bundle: .module)
    }

    private func select(_ index: Int) {
        guard steps.indices.contains(index) else { return }
        selection = steps[index].id
    }
}

// What the step did, who did it where and when, and which of its media to show.
private struct StepHeading: View {
    let model: RecordingModel
    let step: RecordingModel.Step
    @Binding var media: RecordingMedia?

    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: RecordingWords.action(step))
                    .font(.title2.bold())
                    .accessibilityAddTraits(.isHeader)
                Text(
                    verbatim: RecordingWords.line(
                        of: step, agent: model.export?.document.agent, machine: model.machine?.name)
                )
                .font(.title3)
                .foregroundStyle(.secondary)
            }
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            if step.media.count > 1 {
                Picker(selection: $media) {
                    ForEach(step.media, id: \.self) { media in
                        Text(verbatim: RecordingWords.media(media)).tag(RecordingMedia?.some(media))
                    }
                } label: {
                    Text("Show", bundle: .module)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                .accessibilityIdentifier("agents.recording.media")
            }
        }
    }
}

private struct RecordingInfo: View {
    let model: RecordingModel

    var body: some View {
        Form {
            if let machine = model.machine {
                row(Text("Machine", bundle: .module), machine.name)
                row(Text("System", bundle: .module), LibraryWords.system(machine.system))
                row(Text("Engine", bundle: .module), LibraryWords.engine(machine.engine))
            }
            row(Text("Agent", bundle: .module), model.export.map { RecordingWords.agent($0.document.agent) } ?? "")
            row(Text("Session", bundle: .module), model.export?.document.sessionID ?? "")
            row(Text("Span", bundle: .module), RecordingWords.span(model.opened, model.closed?.date))
            row(Text("Ended Because", bundle: .module), RecordingWords.reason(model.closed?.reason))
        }
        .formStyle(.columns)
        .textSelection(.enabled)
        .scenePadding()
        .frame(maxWidth: 420)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("agents.recording.header")
    }

    private func row(_ label: Text, _ value: String) -> some View {
        ReadableRow(label) {
            Text(verbatim: value)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct RecordingSteps: View {
    let model: RecordingModel
    @Binding var selection: RecordingModel.Step.ID?
    @FocusState private var isFocused: Bool

    var body: some View {
        ScrollViewReader { scroll in
            List(model.steps, selection: $selection.focusing($isFocused)) { step in
                StepRow(step: step)
            }
            .pageList()
            .focused($isFocused)
            .onChange(of: selection) { _, step in
                if let step { scroll.scrollTo(step) }
            }
        }
        .accessibilityLabel(Text("Steps", bundle: .module))
        .accessibilityIdentifier("agents.recording.steps")
    }
}

// A step, its time, and as symbols what went wrong and what it has to show.
private struct StepRow: View {
    let step: RecordingModel.Step

    var body: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: RecordingWords.action(step))
                if let time = step.time {
                    Text(verbatim: time.formatted(date: .omitted, time: .standard))
                        .font(.subheadline)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
            HStack(spacing: 4) {
                if let result = step.result, result != .ok {
                    Image(systemName: result.symbolName)
                        .help(result.title)
                        .accessibilityLabel(Text(verbatim: result.title))
                }
                // Every step has its details.
                ForEach(step.media.filter { $0 != .details }, id: \.self) { media in
                    let words = RecordingWords.mediaLabel(media, unchanged: step.unchanged)
                    Image(systemName: RecordingWords.symbolName(of: media, unchanged: step.unchanged))
                        .help(words)
                        .accessibilityLabel(Text(verbatim: words))
                }
            }
            .foregroundStyle(.secondary)
        }
        .padding(.vertical, 3)
    }
}
