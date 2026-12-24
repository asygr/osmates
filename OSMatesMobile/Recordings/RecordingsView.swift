import OSMatesMobileDomain
import OSMatesMobilePresentation
import SwiftUI

struct RecordingsView: View {
    let reference: MachineReference
    @State private var model: RecordingsModel
    @Environment(AppModel.self) private var app

    init(_ reference: MachineReference, in library: LibraryModel) {
        self.reference = reference
        _model = State(initialValue: RecordingsModel(reference, in: library))
    }

    var body: some View {
        Group {
            switch model.page {
            case .loading: ProgressView()
            case .failed(let failure):
                NotReadView(failure: failure, macName: app.library.mac(reference.macID)?.mac.name ?? "") {
                    await model.read()
                }
            case .shown: list
            }
        }
        .navigationTitle("Recordings")
        .navigationBarTitleDisplayMode(.inline)
        .saysWhenRead(from: reference.macID)
        .task(id: app.library.mark(of: reference)) { await model.read() }
    }

    private var list: some View {
        List {
            Section {
                ForEach(model.recordings) { recording in
                    NavigationLink(value: Route.recording(recording, of: reference)) {
                        RecordingRow(recording: recording)
                    }
                }
                if model.hasMore {
                    ProgressView()
                        .frame(maxWidth: .infinity)
                        .listRowBackground(Color.clear)
                        .task(id: model.recordings.count) { await model.readMore() }
                }
            } footer: {
                if !model.isRecording, !model.recordings.isEmpty {
                    Text("New sessions aren’t recorded. Turn on recording for this machine in OSMates on your Mac.")
                }
            }
        }
        .overlay {
            if model.recordings.isEmpty {
                if model.isRecording {
                    ContentUnavailableView(
                        "No Recordings", systemImage: "film",
                        description: Text("What agents do on this machine is recorded and comes up here."))
                } else {
                    ContentUnavailableView(
                        "Recording Is Off", systemImage: "film",
                        description: Text("Turn it on for this machine in OSMates on your Mac."))
                }
            }
        }
        .refreshable { await model.read() }
    }
}

private struct RecordingRow: View {
    let recording: Recording

    var body: some View {
        VStack(alignment: .leading) {
            Text(verbatim: recording.agent).font(.headline)
            Text(verbatim: recording.startedAt.shortMoment)
            Group {
                if let length = recording.length {
                    Text("\(length), \(recording.stepCount) steps", comment: "How long an agent worked, and its steps")
                } else {
                    Text("Still being recorded")
                }
            }
            .foregroundStyle(.secondary)
        }
        .font(.subheadline)
        .accessibilityElement(children: .combine)
    }
}

extension Recording {
    // Nil while it goes on.
    var length: String? {
        endedAt.map {
            Duration.seconds(max($0.timeIntervalSince(startedAt).rounded(), 1))
                .formatted(.units(allowed: [.hours, .minutes, .seconds], width: .abbreviated, maximumUnitCount: 2))
        }
    }
}
