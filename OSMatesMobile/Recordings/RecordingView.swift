import OSMatesMobileDomain
import OSMatesMobilePresentation
import SwiftUI

// The videos or the pictures of a session, and what the agent did in it.
struct RecordingView: View {
    @State private var model: RecordingModel
    @State private var player: RecordingPlayer?
    @Environment(AppModel.self) private var app
    @Environment(\.verticalSizeClass) private var height

    private let recording: Recording
    private let machine: MachineReference

    init(_ recording: Recording, of machine: MachineReference, in library: LibraryModel) {
        self.recording = recording
        self.machine = machine
        let model = RecordingModel(recording, of: machine, in: library)
        _model = State(initialValue: model)
    }

    private var macName: String { app.library.mac(machine.macID)?.mac.name ?? "" }

    var body: some View {
        Group {
            switch model.page {
            case .loading: ProgressView()
            case .failed(let failure): NotReadView(failure: failure, macName: macName) { await model.read() }
            case .shown: page
            }
        }
        .navigationTitle(Text(verbatim: recording.agent))
        .navigationSubtitle(Text(verbatim: recording.startedAt.shortMoment))
        .navigationBarTitleDisplayMode(.inline)
        .task {
            if player == nil { player = RecordingPlayer(model) }
            await model.read()
        }
        .onDisappear { player?.pause() }
    }

    private var page: some View {
        // On a phone on its side the steps have no room under the picture.
        let isLow = height == .compact
        let layout = isLow ? AnyLayout(HStackLayout(spacing: 0)) : AnyLayout(VStackLayout(spacing: 0))
        return GeometryReader { space in
            layout {
                VStack(spacing: 0) {
                    stage.frame(maxHeight: isLow ? .infinity : min(space.size.width * 0.625, space.size.height * 0.6))
                    StepButtons(model: model, video: model.showsVideo ? player?.videoID : nil) { goesOn in
                        move { await goesOn ? model.goOn() : model.goBack() }
                    }
                }
                .frame(width: isLow ? space.size.width * 0.55 : nil)
                RecordingSteps(model: model) { id in move { await model.choose(id) } }
            }
        }
    }

    @ViewBuilder private var stage: some View {
        if let player, model.showsVideo {
            if player.hasFailed {
                NotReadView(failure: player.failure ?? .unreachable, macName: macName) { player.loadAgain() }
            } else {
                PlayerView(player: player.player).aspectRatio(16 / 10, contentMode: .fit)
            }
        } else {
            StepPicture(picture: model.picture, macName: macName) {
                if let id = model.currentID { await model.choose(id) }
            }
        }
    }

    private func move(_ body: @escaping () async -> VideoPlace?) {
        Task {
            let old = model.currentID
            if let place = await body() { player?.show(place) } else if !model.showsVideo { player?.pause() }
            guard let step = model.current, step.id != old else { return }
            AccessibilityNotification.Announcement(step.step.title).post()
        }
    }
}

private struct StepButtons: View {
    let model: RecordingModel
    let video: String?
    let go: (_ goesOn: Bool) -> Void

    var body: some View {
        HStack {
            button("Previous Step", "chevron.backward", goesOn: false).disabled(!model.canGoBack)
            Spacer()
            if model.recording.videos.count > 1, let video, let number = model.number(of: video) {
                Text("Video \(number) of \(model.recording.videos.count)", comment: "Which video of a recording plays")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                Spacer()
            }
            button("Next Step", "chevron.forward", goesOn: true).disabled(!model.canGoOn)
        }
        .padding(.horizontal)
        .padding(.vertical, 8)
    }

    private func button(_ title: LocalizedStringKey, _ symbol: String, goesOn: Bool) -> some View {
        Button {
            go(goesOn)
        } label: {
            Label(title, systemImage: symbol).frame(minWidth: 44, minHeight: 28)
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.bordered)
        .buttonBorderShape(.capsule)
        .controlSize(.large)
    }
}

private struct StepPicture: View {
    let picture: RecordingModel.Picture
    let macName: String
    let again: () async -> Void

    var body: some View {
        switch picture {
        case .none:
            ContentUnavailableView("No Picture of This Step", systemImage: "photo")
        case .loading: ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        case .shown(let data):
            if let image = UIImage(data: data) {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .accessibilityLabel("The machine’s screen at this step")
            } else {
                ContentUnavailableView("No Picture of This Step", systemImage: "photo")
            }
        case .failed(let failure): NotReadView(failure: failure, macName: macName, again: again)
        }
    }
}

private struct RecordingSteps: View {
    let model: RecordingModel
    let choose: (String) -> Void
    @Environment(\.accessibilityReduceMotion) private var reducesMotion

    // With one video there is nothing to tell apart.
    private func number(of step: RecordingStep) -> Int? {
        guard model.recording.videos.count > 1, let place = step.place else { return nil }
        return model.number(of: place.videoID)
    }

    var body: some View {
        ScrollViewReader { scroll in
            List {
                Section {
                    ForEach(model.steps) { step in
                        let isCurrent = step.id == model.currentID
                        Button {
                            choose(step.id)
                        } label: {
                            StepRow(step: step, video: number(of: step))
                        }
                        .tint(.primary)
                        .listRowBackground(isCurrent ? Color.accentColor.opacity(0.18) : nil)
                        .accessibilityAddTraits(isCurrent ? .isSelected : [])
                    }
                    if model.hasMore {
                        ProgressView()
                            .frame(maxWidth: .infinity)
                            .listRowBackground(Color.clear)
                            .task(id: model.steps.count) { await model.readMore() }
                    }
                    if !model.hasMore, !model.steps.isEmpty, let end = model.recording.end {
                        Text(verbatim: end.text)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .listRowSeparator(.hidden, edges: .bottom)
                    }
                }
            }
            .listStyle(.plain)
            .overlay {
                if model.steps.isEmpty {
                    ContentUnavailableView("No Steps", systemImage: "list.bullet.rectangle")
                }
            }
            .onChange(of: model.currentID) {
                guard let id = model.currentID else { return }
                withAnimation(reducesMotion ? nil : .default) { scroll.scrollTo(id) }
            }
        }
    }
}

private struct StepRow: View {
    let step: RecordingStep
    let video: Int?
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        // At the largest sizes the words need the width.
        let layout =
            typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout(alignment: .firstTextBaseline))
        layout {
            ActivityRow(step: step.step)
            if !typeSize.isAccessibilitySize { Spacer() }
            if let place = step.place {
                let time = Duration.seconds(place.second).formatted(.time(pattern: .minuteSecond))
                Group {
                    if let video {
                        Text("Video \(video), \(time)", comment: "Which video of a recording shows a step, and where")
                    } else {
                        Text(verbatim: time)
                    }
                }
                .font(.footnote)
                .monospacedDigit()
                .foregroundStyle(.secondary)
            }
        }
        .contentShape(.rect)
    }
}

extension Recording.End {
    fileprivate var text: String {
        switch self {
        case .sessionEnded: String(localized: "The agent’s session ended.")
        case .recordingTurnedOff: String(localized: "Recording was turned off.")
        case .machineDeleted: String(localized: "The machine was deleted.")
        case .limitReached: String(localized: "It reached its longest length. The next recording goes on from here.")
        case .osmatesStopped: String(localized: "OSMates stopped on your Mac.")
        case .interrupted: String(localized: "OSMates stopped on your Mac before it finished this recording.")
        }
    }
}
