import Foundation
import OSMatesDomain
import OSMatesPresentation
import OSMatesTesting
import Testing

@testable import OSMatesInterface

// A paired Mac's machine window words what happens on the Mac that runs the machine (ADR-0174).
@MainActor
@Suite struct RemoteMachineWordsTests {
    func model(state: VirtualMachineState = .running) -> RemoteMachineModel {
        RemoteMachineModel(
            machine: RemoteMachine(id: VirtualMachineID(), name: "win11", state: state, system: .windows),
            on: "Studio",
            connection: RemoteMachineModel.Connection(
                view: .frames(open: { FakeViewChannel() }, decoder: FakeFrameDecoder(admitting: true)),
                signIn: { _ in .verified },
                control: { _ in }, sessionUndo: { nil }, undoAgentSession: { _, _ in }, power: { _ in }))
    }

    // ADR-0077 point 10, the machine window's question with the Mac that keeps the copies.
    @Test func theUndoQuestionNamesTheMacThatKeepsTheMachine() {
        let undo = RemoteSessionUndo(
            snapshot: UUID(), createdAt: Date(timeIntervalSince1970: 1_800_000_000), agent: "Codex",
            savedFirst: .wholeMachine)
        let words = RemoteMachineWords.undoAgentSession(undo, of: model())
        #expect(words.title.contains("Codex") && words.title.contains("“win11”"))
        #expect(words.message.contains("“Studio”") && !words.message.contains("this Mac"))
        #expect(RemoteMachineWords.undoAgentSession(undo, of: model(state: .stopped)).message != words.message)
    }

    @Test func eachCommandSaysWhatTheOtherMacDidNotDo() {
        let titles = [
            RemoteMachineModel.ActionFailure.refused(.power(.shutDown), Explanation(problem: "x")),
            .refused(.power(.suspend), Explanation(problem: "x")), .noSessionSnapshot,
        ].map { RemoteMachineWords.failureTitle($0, machine: "win11") }
        #expect(Set(titles).count == titles.count)
        #expect(RemoteMachineWords.failureMessage(.noSessionSnapshot, machine: "win11").contains("“win11”"))
        #expect(
            RemoteMachineWords.failureMessage(
                .refused(.endAgentSession, Explanation(problem: "No agent.")), machine: "win11") == "No agent.")
        #expect(RemoteMachineWords.help(of: .suspend, mac: "Studio").contains("“Studio”"))
    }

    // The machine window and this one show the same entries (ADR-0048).
    @Test(arguments: [GuestOperatingSystem.windows, .linux, .macOS])
    func everySendKeysEntryHasItsOwnTitle(system: GuestOperatingSystem) {
        for keyboard in [SendKeys.Keyboard.everyKey, .framework] {
            let groups = SendKeys.groups(for: system, keyboard: keyboard).joined()
            let entries = groups + SendKeys.lacking(for: system, keyboard: keyboard)
            let titles = entries.map(SendKeysWords.title)
            #expect(Set(titles).count == titles.count && titles.allSatisfy { !$0.isEmpty }, "\(system) \(keyboard)")
        }
        #expect(SendKeysWords.help(.controlAltDelete, system: .linux) != nil)
        #expect(SendKeysWords.help(.controlAltDelete, system: .windows) == nil)
    }
}
