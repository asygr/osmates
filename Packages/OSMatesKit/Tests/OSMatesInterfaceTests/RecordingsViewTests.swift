import OSMatesApplication
import OSMatesDomain
import OSMatesExpectations
import OSMatesPresentation
import OSMatesTesting
import SwiftUI
import Testing

@testable import OSMatesInterface

@MainActor
@Suite(.timeLimit(.minutes(1))) struct RecordingsViewTests {
    @Test func aRecordingPushedOnTheListIsRead() async throws {
        let store = FakeRecordingStore()
        let machine = RecordedMachine(
            id: VirtualMachineID(), name: "dev", system: .linux, engine: .virtualization, setting: .on)
        let id = RecordingID()
        let opened = Date(timeIntervalSince1970: 1_000)
        let index =
            try RecordingIndexLine.open(
                at: opened, seq: 1, by: AuditActor(kind: .agent, session: "500@1000", client: "codex"),
                machine: machine
            ).line
            + RecordingIndexLine.close(at: opened + 60, reason: .sessionEnded, calls: 0, files: 0, bytes: 0).line
        store.seed(id, machine: machine.id, files: [RecordingFiles.index: index])
        let service = RecordingReader(store: store)
        let audit = AuditReader(
            store: FakeAuditStore(), heads: FakeAuditHeads(),
            snapshot: { AuditSnapshot(file: nil, length: 0, head: nil, time: .now) })
        let recordings = RecordingsModel(
            service: service, audit: audit, edition: FakeEditionSource(.beta), write: { _, _ in [] })
        var made: [RecordingModel] = []
        let files = FakeHostFileSystem()
        let handlers = AgentsHandlers(recording: {
            let model = RecordingModel(
                id: $0, recordings: service, audit: audit, reader: RecordingFileReader(files: files), files: files,
                quickLookFolder: URL(filePath: "/tmp/quicklook"))
            made.append(model)
            return model
        })
        let view = NavigationSplitView {
            List { Text(verbatim: "Recordings") }
        } detail: {
            RecordingsView()
        }
        .environment(\.agentsHandlers, handlers)
        .environment(recordings)
        try await SettingsWindowHost.hosted(view) { host in
            recordings.path = [RecordingsModel.Opened(id: id)]
            try await eventually {
                host.layoutSubtreeIfNeeded()
                return made.last?.export != nil
            }
        }
    }
}
