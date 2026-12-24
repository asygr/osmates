import Foundation
import OSMatesFakeMac
import OSMatesRemoteAPI

extension FakeContents {
    // One session with a video and one of pictures alone. The words are the Mac's.
    mutating func addDemoRecordings(until now: Date) {
        recorded = ["ubuntu"]
        let picture = pictures["ubuntu"]?.png ?? Data()
        let video =
            Bundle.module.url(forResource: "ubuntu-recording", withExtension: "mp4")
            .flatMap { try? Data(contentsOf: $0) } ?? Data()
        let tested = now - 48 * 60
        let built = now - 26 * 3600
        recordings = [
            "ubuntu": [
                Recorded(
                    .init(
                        id: "recording-2", agent: "Claude Code", sessionId: "session-2", startedAt: tested,
                        endedAt: tested + 24, stepCount: 6, sizeBytes: Int64(video.count + picture.count),
                        videoId: "video-1", videoSeconds: 24),
                    steps: [
                        step("1", tested - 3, .look, "Looked at the screen", picture: "screen"),
                        step("2", tested + 1, ._type, "Typed on the keyboard", second: 1),
                        step("3", tested + 5.6, ._type, "Pressed a key", second: 5.6),
                        step("4", tested + 10, .look, "Looked at the screen", picture: "screen", second: 10),
                        step("5", tested + 17, .look, "Looked at the screen", picture: "screen", second: 17),
                        step("6", tested + 21, .run, "Ran a command", program: "git", second: 21),
                    ], media: ["video-1": video, "screen": picture]),
                Recorded(
                    .init(
                        id: "recording-1", agent: "Codex", sessionId: "session-1", startedAt: built,
                        endedAt: built + 340, stepCount: 3, sizeBytes: Int64(picture.count)),
                    steps: [
                        step("11", built + 4, .look, "Looked at the screen", agent: "Codex", picture: "screen"),
                        step("12", built + 90, .run, "Ran a command", agent: "Codex", program: "make"),
                        step(
                            "13", built + 330, .copyFile, "Asked to copy a file to the Mac", agent: "Codex",
                            outcome: .refused),
                    ], media: ["screen": picture]),
            ]
        ]
    }

    private func step(
        _ id: String, _ time: Date, _ action: Schemas.ActivityStep.ActionPayload.Value1Payload, _ title: String,
        agent: String = "Claude Code", program: String? = nil, picture: String? = nil, second: Double? = nil,
        outcome: Schemas.ActivityStep.OutcomePayload.Value1Payload = .done
    ) -> Schemas.RecordingStep {
        .init(
            step: .init(
                id: id, time: time, actor: .init(kind: .init(.agent), name: agent), action: .init(action),
                title: title, program: program, outcome: .init(outcome)),
            pictureId: picture, videoSeconds: second)
    }
}
