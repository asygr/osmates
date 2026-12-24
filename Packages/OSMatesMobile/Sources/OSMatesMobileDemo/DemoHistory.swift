import Foundation
import OSMatesFakeMac
import OSMatesRemoteAPI
import OSMatesRemoteProtocol

extension FakeContents {
    // What was done with the example machines before the demo began.
    mutating func addDemoHistory(until now: Date) {
        func ago(_ minutes: Double) -> Date { now - minutes * 60 }
        let day = 24 * 60.0

        snapshots = [
            "ubuntu": [
                snapshot(
                    "ubuntu-4", nil, "Before Claude Code’s session", ago(48), .diskAndMemory, .agentSession, 420,
                    occasion: .init(kind: .init(.beforeAgentSession), subject: "Claude Code")),
                snapshot("ubuntu-3", "Node 26 works", "Node 26 works", ago(1.2 * day), .diskAndMemory, .person, 2_100),
                snapshot(
                    "ubuntu-2", nil, "Daily snapshot", ago(2 * day), .disk, .schedule, 640,
                    occasion: .init(kind: .init(.daily))),
                snapshot(
                    "ubuntu-1", "Clean install", "Clean install", ago(12 * day), .disk, .person, 310, isKept: true),
            ],
            "windows": [
                snapshot("windows-2", "Visual Studio", "Visual Studio", ago(3 * day), .diskAndMemory, .person, 7_800),
                snapshot(
                    "windows-1", nil, "Before new Windows drivers", ago(20 * day), .disk, .beforeDrivers, 3_900,
                    occasion: .init(kind: .init(.beforeWindowsDrivers), subject: "virtio-win 0.1.302")),
            ],
            "macos": [snapshot("macos-1", "Signed in", "Signed in", ago(5 * day), .disk, .person, 900)],
        ]
        undo = [
            "ubuntu": .init(
                snapshotId: "ubuntu-4", agent: "Claude Code", sessionId: "session-2", returnsTo: ago(48),
                savesFirst: .init(.diskAndMemory), turnsOff: true, copiedFiles: true)
        ]
        activity = [
            "ubuntu": [
                step("u9", ago(2), .agent, "Claude Code", .run, .ranProgram, program: "npm"),
                step("u8", ago(6), .agent, "Claude Code", .writeFile, .wroteFile),
                step("u7", ago(9), .agent, "Claude Code", .run, .ranProgram, program: "git"),
                step(
                    "u6", ago(14), .agent, "Claude Code", .copyFile, .copiedToMac,
                    outcome: .refused),
                step("u5", ago(31), .agent, "Claude Code", .look, .lookedAtScreen),
                step("u4", ago(48), .agent, "Claude Code", .startSession, .startedSession),
                step("u3", ago(60), .person, "You", .power, .started, session: nil),
                step("u2", ago(1.2 * day), .person, "You", .takeSnapshot, .tookSnapshot, session: nil),
                step("u1", ago(2 * day), .osmates, "OSMates", .takeSnapshot, .tookSnapshot, session: nil),
            ],
            "windows": [
                step("w2", ago(95), .person, "You", .power, .started, session: nil),
                step(
                    "w1", ago(3 * day), .person, "You", .takeSnapshot, .tookSnapshot, session: nil),
            ],
            "macos": [step("m1", ago(1.5 * day), .person, "You", .power, .suspended, session: nil)],
        ]
    }

    static var demoCatalog: [Schemas.CatalogSystem] {
        let gib = Int64(1) << 30
        func system(
            _ id: String, _ title: String, _ system: Schemas.System.Value1Payload,
            _ password: Schemas.CatalogSystem.PasswordPayload.Value1Payload = .required, memory: Int64 = 8,
            disk: Int64 = 64, kind: Schemas.CatalogSystem.KindPayload.Value1Payload = .system,
            problem: Schemas.Problem? = nil
        ) -> Schemas.CatalogSystem {
            .init(
                id: id, title: title, system: .init(system), kind: .init(kind), isAvailable: problem == nil,
                problem: problem, password: .init(password), takesUserName: system != .macOS,
                cpuCount: .init(minimum: 1, maximum: 12, step: 1, _default: 4),
                memoryBytes: .init(minimum: 2 * gib, maximum: 48 * gib, step: gib, _default: memory * gib),
                diskBytes: .init(minimum: 16 * gib, maximum: 1024 * gib, step: 16 * gib, _default: disk * gib))
        }
        let needsFile = ProblemError(409, .creationNeedsMac, "Choose its installer on the Mac.").problem
        return [
            system("ubuntu", "Ubuntu 26.04 LTS", .linux), system("debian", "Debian 13", .linux),
            system("fedora", "Fedora 44", .linux),
            system("ubuntu-desktop", "Ubuntu Desktop", .linux, kind: .desktop),
            system("macos", "macOS 27", .macOS, .notAsked, disk: 96),
            system("windows", "Windows 11", .windows, disk: 128, problem: needsFile),
            .init(
                id: "template-base", title: "Debian Base", system: .init(.linux), kind: .init(.template),
                machineId: "base", isAvailable: true, password: .init(.notAsked), takesUserName: false),
        ]
    }

    private func snapshot(
        _ id: String, _ name: String?, _ title: String, _ time: Date,
        _ contents: Schemas.Snapshot.ContentsPayload.Value1Payload,
        _ origin: Schemas.Snapshot.OriginPayload.Value1Payload, _ megabytes: Int64, isKept: Bool = false,
        occasion: Schemas.SnapshotOccasion? = nil
    ) -> Schemas.Snapshot {
        .init(
            id: id, name: name, title: title, occasion: occasion, createdAt: time, contents: .init(contents),
            origin: .init(origin),
            isKept: isKept, hasPicture: contents == .diskAndMemory, reclaimableBytes: megabytes << 20)
    }

    private func step(
        _ id: String, _ time: Date, _ actor: Schemas.ActorKind.Value1Payload, _ name: String,
        _ action: Schemas.ActivityStep.ActionPayload.Value1Payload,
        _ event: Schemas.ActivityStep.EventPayload.Value1Payload, session: String? = "session-2",
        program: String? = nil, outcome: Schemas.ActivityStep.OutcomePayload.Value1Payload = .done
    ) -> Schemas.ActivityStep {
        .init(
            id: id, time: time, sessionId: session, actor: .init(kind: .init(actor), name: name),
            action: .init(action), event: .init(event), title: event.rawValue, program: program, outcome: .init(outcome)
        )
    }
}
