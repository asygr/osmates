import Foundation
import OSMatesFakeMac
import OSMatesRemoteAPI

extension FakeContents {
    // One session whose video goes on after a person had the machine for a while, and one of pictures alone. The words
    // are the Mac's.
    mutating func addDemoRecordings(until now: Date) {
        recorded = ["ubuntu"]
        let picture = pictures["ubuntu"]?.png ?? Data()
        let videos = ["ubuntu-recording-1", "ubuntu-recording-2"].map { name in
            Bundle.module.url(forResource: name, withExtension: "mp4").flatMap { try? Data(contentsOf: $0) } ?? Data()
        }
        let tested = now - 48 * 60
        let built = now - 26 * 3600
        recordings = [
            "ubuntu": [
                Recorded(
                    .init(
                        id: "recording-2", agent: "Claude Code", sessionId: "session-2", startedAt: tested,
                        endedAt: tested + 69, endReason: .init(.sessionEnded), stepCount: 6,
                        sizeBytes: Int64(videos[0].count + videos[1].count + picture.count),
                        videos: [
                            .init(id: "video-1", startedAt: tested, seconds: 15),
                            .init(id: "video-2", startedAt: tested + 60, seconds: 9),
                        ]),
                    steps: [
                        step("1", tested - 3, .look, .lookedAtScreen, picture: "screen"),
                        step("2", tested + 1, ._type, .typedText, in: ("video-1", 1)),
                        step("3", tested + 5.6, ._type, .usedInput, in: ("video-1", 5.6)),
                        step("4", tested + 10, .look, .lookedAtScreen, picture: "screen", in: ("video-1", 10)),
                        step("5", tested + 62, .look, .lookedAtScreen, picture: "screen", in: ("video-2", 2)),
                        step("6", tested + 66, .run, .ranProgram, program: "git", in: ("video-2", 6)),
                    ], media: ["video-1": videos[0], "video-2": videos[1], "screen": picture]),
                Recorded(
                    .init(
                        id: "recording-1", agent: "Codex", sessionId: "session-1", startedAt: built,
                        endedAt: built + 340, endReason: .init(.recordingTurnedOff), stepCount: 3,
                        sizeBytes: Int64(picture.count), videos: []),
                    steps: [
                        step("11", built + 4, .look, .lookedAtScreen, agent: "Codex", picture: "screen"),
                        step("12", built + 90, .run, .ranProgram, agent: "Codex", program: "make"),
                        step(
                            "13", built + 330, .copyFile, .copiedToMac, agent: "Codex",
                            outcome: .refused),
                    ], media: ["screen": picture]),
            ]
        ]
    }

    private func step(
        _ id: String, _ time: Date, _ action: Schemas.ActivityStep.ActionPayload.Value1Payload,
        _ event: Schemas.ActivityStep.EventPayload.Value1Payload,
        agent: String = "Claude Code", program: String? = nil, picture: String? = nil,
        in place: (video: String, second: Double)? = nil,
        outcome: Schemas.ActivityStep.OutcomePayload.Value1Payload = .done
    ) -> Schemas.RecordingStep {
        .init(
            step: .init(
                id: id, time: time, actor: .init(kind: .init(.agent), name: agent), action: .init(action),
                event: .init(event), title: event.rawValue, program: program, outcome: .init(outcome)),
            pictureId: picture, videoId: place?.video, videoSeconds: place?.second)
    }
}
