import Foundation
import OSMatesApplication
import OSMatesDomain
import OSMatesPresentation
import Testing

@testable import OSMatesInterface

@Suite struct AgentWordsTests {
    static let claude = AgentClient(
        key: "k", kind: .team, name: "claude-code", organization: "Anthropic PBC",
        signer: "Developer ID Application: Anthropic PBC (Q6L2SF6YDW)")
    static let dev = VirtualMachineID()

    static func question(_ subject: ApprovalSubject, kind: AgentClient.Kind = .team) -> ApprovalRequest {
        var client = claude
        client.kind = kind
        return ApprovalRequest(sequence: 1, client: client, subject: subject, createdAt: .now)
    }

    static func row(
        _ target: PermissionTarget, viewOnly: Bool = false, lasting: PermissionsModel.Lasting = .always,
        isMade: Bool = false
    ) -> PermissionsModel.Row {
        .init(id: .init(client: "k", target: target), viewOnly: viewOnly, lasting: lasting, isMade: isMade)
    }

    // A notification has no pop-up, so its text ends with the length its Allow gives.
    @Test func aNoticeSaysHowLongItsAllowLasts() {
        let machine = ApprovalSubject.machine(Self.dev, name: "dev", shares: [])
        let notices = [AgentClient.Kind.team, .unsigned, .unidentified].map {
            AgentWords.notice(Self.question(machine, kind: $0))
        }
        #expect(Set(notices).count == 3)
        for (notice, kind) in zip(notices, [AgentClient.Kind.team, .unsigned, .unidentified]) {
            let detail = Self.question(machine, kind: kind).detail(in: .app)
            #expect(notice.hasPrefix(detail) && notice.count > detail.count, "\(notice)")
        }
        let deletion = Self.question(.deleteMachine(Self.dev, name: "dev", snapshots: 2))
        #expect(AgentWords.notice(deletion) == deletion.detail(in: .app), "it has no Allow")
    }

    @Test func voiceOverHearsTheQuestionTheMacAndWhatItGives() {
        let question = Self.question(.machine(Self.dev, name: "dev", shares: []))
        let spoken = AgentWords.spoken(WaitingQuestion(question, mac: RemoteDeviceID(), macName: "Studio"))
        #expect(spoken.hasPrefix(question.title(in: .app)) && spoken.hasSuffix(question.detail(in: .app)))
        #expect(spoken.contains("“Studio”"))
    }

    @Test func aRowSaysWhatItGivesAndUntilWhen() {
        let end = Date(timeIntervalSince1970: 2_000_000_000)
        let machine = PermissionTarget.machine(Self.dev)
        let access = [Self.row(machine), Self.row(machine, viewOnly: true), Self.row(machine, isMade: true)]
            .map { AgentWords.access($0, by: Self.claude) }
        #expect(Set(access).count == 3 && access[2].contains("“claude-code”"))
        #expect(
            AgentWords.access(Self.row(machine, viewOnly: true, isMade: true), by: Self.claude) == access[1],
            "View Only holds over having made it")
        #expect(AgentWords.lasting(.until(end)).contains(Formats.precise(end)))
        #expect(AgentWords.target(machine, names: [Self.dev: "dev"]) == "“dev”")
        #expect(AgentWords.target(machine, names: [:]) == Self.dev.description)
    }

    // A path is the agent's word, so its control characters show as escapes.
    @Test func aFolderShowsFromHomeWithItsDirection() {
        let path = NSHomeDirectory() + "/site\u{1B}[31m"
        let target = AgentWords.target(.folder(path: path, access: .from), names: [:])
        #expect(target.hasPrefix("~/site") && !target.contains("\u{1B}"))
        #expect(AgentWords.access(.from) != AgentWords.access(.into))
    }
}
