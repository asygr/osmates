import Foundation
import OSMatesApplication
import OSMatesDomain
import OSMatesInterface
import Testing

@testable import OSMatesPresentation

// Permissions' rows, creator rows and the Agent Question window's titles in the app's own words (ADR-0155 point 11).
@Suite struct AgentWordsTests {
    static let claude = AgentClient(
        key: "k", kind: .team, name: "claude-code", organization: "Anthropic PBC",
        signer: "Developer ID Application: Anthropic PBC (Q6L2SF6YDW)")
    static let dev = VirtualMachineID()
    static let clone = VirtualMachineID()
    static let names = [dev: "dev", clone: "dev-2"]
    static let end = Date(timeIntervalSince1970: 2_000_000_000)

    static func row(_ lasting: [AgentScope: PermissionsModel.Lasting], asksAgain: Bool = false)
        -> PermissionsModel.TargetRow
    {
        PermissionsModel.TargetRow(
            client: "k", target: .machine(dev), scopes: Set(lasting.keys), folders: [], until: nil,
            duration: .always, asksAgain: asksAgain, lasting: lasting)
    }

    @Test func aRowSaysWhatItGivesAndUntilWhen() {
        let always = Self.row([.observe: .always, .input: .always, .execUser: .always])
        let listed = ["see the screen", "type and click", "run programs"].formatted(.list(type: .and))
        #expect(AgentWords.scopes(always.scopes, on: always.target) == "S" + listed.dropFirst())
        #expect(AgentWords.lasting(always) == "Always")
        let day = Self.row([.observe: .until(Self.end)])
        #expect(AgentWords.lasting(day) == "Until \(Formats.precise(Self.end))")
        let mixed = Self.row([.observe: .always, .hostTransfer: .until(Self.end)])
        #expect(AgentWords.lasting(mixed) == "Partly until \(Formats.precise(Self.end))")
        #expect(AgentWords.lasting(Self.row([.observe: .always, .input: .session])) == "Partly for its session")
        let twoEnds = Self.row([.observe: .until(Self.end), .input: .until(Self.end.addingTimeInterval(3600))])
        #expect(AgentWords.lasting(twoEnds) == "Partly until \(Formats.precise(Self.end))", "24 Hours given twice")
        #expect(AgentWords.lasting(Self.row([.observe: .always], asksAgain: true)) == "Asks again first")
    }

    @Test func aCreatorRowSaysWhereItsAccessComesFrom() {
        let clone = CreatorAccess(machine: Self.clone, client: "k", scopes: [.observe], origin: Self.dev)
        let cloned = AgentWords.creator(clone, by: Self.claude, names: Self.names)
        for name in ["“claude-code”", "“dev-2”", "“dev”"] {
            #expect(cloned.contains(name), "\(cloned)")
        }
        #expect(AgentWords.showSource(of: clone, names: Self.names).contains("“dev”"))
        let made = CreatorAccess(machine: Self.dev, client: "k", scopes: [.observe, .input])
        let may = ["see the screen", "type and click"].formatted(.list(type: .and))
        #expect(AgentWords.creator(made, names: Self.names).contains(may))
        #expect(!AgentWords.showSource(of: made, names: Self.names).contains("“dev”"))
        let orphan = CreatorAccess(machine: Self.clone, client: "k", scopes: [], origin: VirtualMachineID())
        #expect(AgentWords.creator(orphan, names: Self.names).contains("“dev-2”"))
    }

    // The window's title, which VoiceOver reads and the Window menu lists, names the agent by its signature.
    @Test func theQuestionIsTheWindowsTitle() throws {
        let subjects: [ApprovalSubject] = [
            .grant(
                GrantQuestion(target: .machine(Self.dev), machineName: "dev", needed: [.observe], offered: [.observe])),
            .deleteMachine(machine: Self.dev, name: "dev", snapshots: 2),
            .egress(
                EgressQuestion(machine: Self.dev, machineName: "dev", rule: try EgressRule("pypi.org"), reason: "pip")),
        ]
        let questions = subjects.map { AgentWords.question($0, client: Self.claude) }
        #expect(Set(questions).count == subjects.count)
        for question in questions {
            #expect(question.contains("“claude-code” by Anthropic PBC") && question.contains("“dev”"), "\(question)")
        }
        #expect(questions[2].contains("pypi.org"))
    }

    // The heading names a signed agent by its name, with who signed it under it; an agent whose signature names nobody
    // says so in the heading itself.
    @Test func theHeadingNamesTheAgentAndTheLineUnderItItsSigner() {
        let grant = ApprovalSubject.grant(
            GrantQuestion(target: .machine(Self.dev), machineName: "dev", needed: [.observe], offered: [.observe]))
        let heading = AgentWords.heading(grant, client: Self.claude)
        #expect(heading.contains("“claude-code”") && !heading.contains("Anthropic"))
        let signed = AgentWords.signed(by: Self.claude.signer ?? "")
        #expect(signed.hasSuffix(" Anthropic PBC (Q6L2SF6YDW)") && !signed.contains("Developer ID"))
        #expect(AgentWords.signed(by: "Apple Development: A (B)").hasSuffix("Apple Development: A (B)"))
        let adHoc = AgentClient(key: "a", kind: .adHoc, name: "runner")
        #expect(AgentWords.heading(grant, client: adHoc) == AgentWords.question(grant, client: adHoc))
        #expect(AgentWords.claim(.reported("claude\u{1B}[31m")).contains("\u{1B}") == false)
    }

    // Two programs of one name differ by who signed them, which the editor's title says.
    @Test func theEditorNamesTheOrganization() {
        #expect(AgentWords.editing(Self.claude, on: "“dev”").contains("Anthropic"))
    }

    @Test func aCopySaysEveryFolderItOpens() {
        for direction in [CopyQuestion.Direction.toGuest, .toMac] {
            let words = AgentWords.copies(direction, in: "/tmp/site")
            #expect(words.contains("site") && !words.contains("/tmp"), "\(words)")
        }
        let long = AgentWords.copies(.toGuest, in: "/tmp/" + String(repeating: "W", count: 200))
        #expect(long.count < 40 && long.contains("…"), "a segment keeps a long name short")
        #expect(AgentWords.copiesDetail(.toGuest, in: "/tmp/site") != AgentWords.copiesDetail(.toMac, in: "/tmp/site"))
        #expect(AgentWords.allowMore(count: 2).contains("2") && !AgentWords.allowMore(count: 0).contains("0"))
    }
}
