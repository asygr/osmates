import Foundation
import OSMatesDomain
import OSMatesTesting
import Testing

@testable import OSMatesApplication

// What a device gets of a recording that has videos, and of files that changed since.
@Suite(.timeLimit(.minutes(1))) struct DeviceRecordingsTests {
    let store = FakeRecordingStore()
    let recordings: DeviceRecordings
    let machine = FoundMachine(
        ListedMachine(status: VirtualMachineStatus(id: VirtualMachineID(), name: "dev", state: .running)))
    let start = Date(timeIntervalSince1970: 1_790_000_000)
    static let short = Data([4, 3, 2, 1])
    static let video = Data(repeating: 7, count: ServedMediaPart.longest + 10)

    init() { recordings = DeviceRecordings(store: store, audit: FakeAuditService(entries: [])) }

    // Two videos, one that osmatesd lost and one that is still written.
    func seed(_ data: Data = video, closed: Bool = true) throws -> RecordingID {
        let id = RecordingID()
        func summary(_ seconds: Double) -> VideoSummary {
            VideoSummary(
                bytes: UInt64(data.count), frames: 9, duration: seconds, width: 1280, height: 800, end: .closed)
        }
        let sha256 = AuditDigest.sha256Hex(Self.video)
        var lines: [RecordingIndexLine] = [
            .open(
                at: start, seq: 1, by: AuditActor(kind: .agent, session: "500@1", client: "Claude Code"),
                machine: RecordedMachine(
                    id: machine.id, name: "dev", system: .linux, engine: .virtualization, setting: .on)),
            .video(at: start, file: "video-1.mp4"),
            .videoEnd(
                at: start + 5, file: "video-1.mp4", end: .closed, summary: summary(5), bytes: 4,
                sha256: AuditDigest.sha256Hex(Self.short)),
            .video(at: start + 10, file: "video-2.mp4"),
            .videoEnd(
                at: start + 40, file: "video-2.mp4", end: .closed, summary: summary(30), bytes: UInt64(data.count),
                sha256: sha256),
            .video(at: start + 50, file: "video-3.mp4"),
            .videoEnd(at: start + 51, file: "video-3.mp4", end: .osmatesdLost, summary: nil, bytes: 1, sha256: "01"),
            .video(at: start + 55, file: "video-4.mp4"),
        ]
        if closed { lines.append(.close(at: start + 60, reason: .sessionEnded, calls: 0, files: 0, bytes: 1)) }
        store.seed(
            id, machine: machine.id,
            files: [
                RecordingFiles.index: try lines.reduce(Data()) { $0 + (try $1.line) }, "video-1.mp4": Self.short,
                "video-2.mp4": data, "video-3.mp4": Data([1]), "video-4.mp4": Data([1]),
            ])
        return id
    }

    @Test func aRecordingHasItsFinishedVideosInOrder() async throws {
        let id = try seed()
        let page = try await recordings.page(of: machine, after: nil, limit: 10)
        let recording = try #require(page.items.first)
        #expect(
            recording.videos == [
                ServedVideo(id: "video-1", startedAt: start, seconds: 5),
                ServedVideo(id: "video-2", startedAt: start + 10, seconds: 30),
                ServedVideo(id: "video-3", startedAt: start + 50, seconds: nil),
            ])
        #expect(recording.id == id && recording.endedAt == start + 60 && recording.endReason == .sessionEnded)
        #expect(!page.isRecording && page.next == nil)
    }

    @Test func aFileComesInPieces() async throws {
        let id = try seed().description
        func part(_ offset: UInt64, _ count: Int) async throws -> ServedMediaPart {
            try await recordings.media("video-2", of: id, on: machine, from: offset, count: count)
        }
        let whole = try await part(0, 0)
        #expect(whole.data.isEmpty && whole.size == UInt64(Self.video.count) && whole.name == "video-2.mp4")
        #expect(try await part(0, .max).data.count == ServedMediaPart.longest)
        #expect(try await part(UInt64(ServedMediaPart.longest), .max).data.count == 10)
        #expect(try await part(.max, 5).data.isEmpty)
        let first = try await recordings.media("video-1", of: id, on: machine, from: 1, count: 9)
        #expect(first.data == Data([3, 2, 1]) && first.name == "video-1.mp4")
        for name in ["video-3", "video-4", "index", "../index", "01"] {
            await #expect(throws: ServedProblem.self, "\(name)") {
                try await recordings.media(name, of: id, on: machine, from: 0, count: 1)
            }
        }
    }

    @Test func aFileThatIsNotWhatWasRecordedIsntSent() async throws {
        let id = try seed(Data([1, 2, 3])).description
        await #expect(throws: ServedProblem.self) {
            try await recordings.media("video-2", of: id, on: machine, from: 0, count: 1)
        }
        #expect(try await recordings.media("video-1", of: id, on: machine, from: 0, count: 1).data == Data([4]))
    }

    @Test func aVideoShowsATimeFromItsStartToItsEnd() {
        let video = ServedVideo(id: "video-2", startedAt: start + 10, seconds: 30)
        #expect(video.place(of: start + 10) == ServedVideoPlace(video: "video-2", second: 0))
        #expect(video.place(of: start + 40) == ServedVideoPlace(video: "video-2", second: 30))
        #expect(video.place(of: start + 9) == nil && video.place(of: start + 41) == nil)
        #expect(ServedVideo(id: "video-3", startedAt: start, seconds: nil).place(of: start) == nil)
    }

    @Test func aRecordingIsOnlyItsOwnMachines() async throws {
        let id = try seed().description
        let other = FoundMachine(
            ListedMachine(status: VirtualMachineStatus(id: VirtualMachineID(), name: "other", state: .running)))
        #expect(try await recordings.page(of: other, after: nil, limit: 10).items.isEmpty)
        await #expect(throws: ServedProblem.self) {
            try await recordings.steps(of: id, on: other, after: 0, limit: 10)
        }
    }

    @Test func theListGoesOnAfterTheLastOne() async throws {
        for _ in 0..<3 { _ = try seed() }
        let first = try await recordings.page(of: machine, after: nil, limit: 2)
        let second = try await recordings.page(of: machine, after: first.next, limit: 2)
        #expect(Set((first.items + second.items).map(\.id)).count == 3 && second.next == nil)
        await #expect(throws: ServedProblem.self) {
            try await recordings.page(of: machine, after: "gone", limit: 2)
        }
    }

    // It has no end to say, and a fixed video isn't waited for.
    @Test func anOpenRecordingIsListed() async throws {
        _ = try seed(closed: false)
        let recording = try #require(try await recordings.page(of: machine, after: nil, limit: 1).items.first)
        #expect(recording.endedAt == nil && recording.endReason == nil && recording.videos.count == 3)
    }
}
