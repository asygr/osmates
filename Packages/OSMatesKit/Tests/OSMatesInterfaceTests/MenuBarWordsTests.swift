import Foundation
import OSMatesApplication
import OSMatesDomain
import OSMatesPresentation
import SwiftUI
import Testing

@testable import OSMatesInterface

// The menu bar extra's lines: the questions, and each machine's status (ADR-0111, ADR-0155).
@MainActor
@Suite struct MenuBarWordsTests {
    static let studio = RemoteDeviceID()

    static func question(_ name: String) -> ApprovalRequest {
        ApprovalRequest(
            id: ApprovalID(), sequence: 1, client: AgentClient(key: name, kind: .team, name: name),
            session: .process(MachineOwner(processIdentifier: 5, startedAt: Date(timeIntervalSince1970: 1))),
            subject: .useAgain(machine: VirtualMachineID(), name: "ubuntu"), createdAt: .now, state: .pending)
    }

    func line(_ questions: [WaitingQuestion]) throws -> String {
        let content = MenuBarContent(
            items: [], isLoaded: true, isUnreachable: false, isUpdating: false, questions: questions)
        return MenuBarWords.questions(try #require(content.questions))
    }

    @Test func oneQuestionNamesItsAgentAndMoreSayHowMany() throws {
        let mine = WaitingQuestion(Self.question("claude-code"))
        let theirs = WaitingQuestion(Self.question("codex"), mac: Self.studio, macName: "Mac mini")

        #expect(try line([mine]).contains(AgentWords.name(mine.question.client)))
        let there = try line([theirs])
        #expect(there.contains(AgentWords.name(theirs.question.client)) && there.contains("“Mac mini”"))
        #expect(try line([mine, theirs]).contains("2"))
    }

    // The window and the extra say it alike.
    @Test func aViewedMachineNamesItsDevicesOnce() throws {
        #expect(ViewedWords.viewed(by: []) == nil)
        let both = try #require(ViewedWords.viewed(by: ["Studio", "iPhone", "Studio"]))
        #expect(both.matches(of: /“Studio”/).count == 1 && both.contains("“iPhone”"), "\(both)")
    }

    // A paused machine's line says what holds it; the overlays have lines of their own.
    @Test func aMachinesFirstLineIsItsPhase() {
        let running = MachineStatus(MachineCondition(phase: .running))
        #expect(MenuBarWords.status(of: running, system: .linux) == MachineStatus.Phase.running.title())
        var held = MachineStatus(MachineCondition(phase: .paused))
        held.phase = .paused(.person)
        let byPerson = MenuBarWords.status(of: held, system: .linux)
        #expect(byPerson == MachineStatus.Phase.paused(nil).title())
        held.phase = .paused(.volumeFull(path: "/m/disk.img"))
        #expect(MenuBarWords.status(of: held, system: .linux) != byPerson)
    }
}
