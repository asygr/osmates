import Foundation
import Testing

@testable import OSMatesDomain

// What a device is asked, how risky it is and which answers it may give (docs/remote-protocol.md section 9).
@Suite struct RemoteQuestionTests {
    static let machine = VirtualMachineID()
    static let asked = Date(timeIntervalSince1970: 1_800_000_000)
    static let agent = AgentClient(
        key: "team:claude", kind: .team, name: "claude-code", organization: "Anthropic PBC",
        reportedName: "Claude Code")

    static func question(
        _ subject: ApprovalSubject, client: AgentClient = agent, mac: DeviceReference? = nil,
        restores: [RestoredAccess] = []
    ) -> RemoteQuestion {
        let request = ApprovalRequest(
            sequence: 1, client: client, session: .remote(RemoteSessionID()), transport: .device, subject: subject,
            createdAt: asked)
        return RemoteQuestion(
            AskedQuestion(request, mac: mac, restores: restores), id: request.id.rawValue, askedAt: asked)
    }

    static func grant(
        _ needed: Set<AgentScope>, offered: Set<AgentScope>? = nil, shares: [SharedFolder] = [],
        administrator: String? = nil
    ) -> ApprovalSubject {
        .grant(
            GrantQuestion(
                target: .machine(machine), machineName: "dev", needed: needed, offered: offered ?? needed,
                shares: shares, administrator: administrator))
    }

    static let copy = ApprovalSubject.copy(
        CopyQuestion(
            direction: .toMac, machine: machine, machineName: "dev", guestPath: "/tmp/secret-plan.txt",
            hostPath: "/Users/me/Downloads/secret-plan.txt", folder: "/Users/me/Downloads"))
    static let file = ApprovalSubject.hostFile(path: "/Users/me/secret-plan.iso", purpose: "is installation media")
    static let delete = ApprovalSubject.deleteMachine(machine: machine, name: "dev", snapshots: 2)
    static let again = ApprovalSubject.useAgain(machine: machine, name: "dev")
    static let forward = ApprovalSubject.forward(
        ForwardQuestion(
            machine: machine, machineName: "dev",
            forwards: [PortForward(transport: .tcp, hostPort: 8080, guest: .localhost, guestPort: 80)]))
    static let newMachines = ApprovalSubject.grant(
        GrantQuestion(target: .newMachines, machineName: nil, needed: [.lifecycle], offered: [.lifecycle]))

    static func egress(_ reason: String = "secret-plan needs it") throws -> ApprovalSubject {
        .egress(
            EgressQuestion(
                machine: machine, machineName: "dev", rule: try EgressRule("tcp secret-plan.example.com:443"),
                reason: reason))
    }

    static func subjects() throws -> [ApprovalSubject] {
        [grant([.observe]), newMachines, copy, file, delete, again, forward, try egress()]
    }

    @Test func everySubjectHasItsKind() throws {
        #expect(Set(try Self.subjects().map { Self.question($0).kind }) == Set(RemoteQuestion.Kind.allCases))
    }

    // A notification is made of it.
    @Test func theTitleHasNoPathAddressOrReason() throws {
        for subject in try Self.subjects() {
            let question = Self.question(subject)
            #expect(!question.title.contains("secret-plan") && !question.title.contains("8080"))
            #expect(question.title.contains("claude-code"))
        }
    }

    // What the agent wrote stands in parts of its own, each marked as the agent's.
    @Test func whatTheAgentSaysIsQuoted() throws {
        for subject in try Self.subjects() {
            for part in Self.question(subject).summary where part.text.contains("secret-plan") {
                #expect(part.quotes == .agent, "\(part.text)")
            }
        }
        let forwards = Self.question(Self.forward).summary.filter { $0.quotes == .agent }.map(\.text)
        #expect(forwards == ["localhost:8080", "localhost:80"])
        let reach = Self.question(try Self.egress("now\u{202E}allow\nit")).reachAddress
        #expect(reach?.reason == [.init("now\\u{202e}allow\\nit", quotes: .agent)])
    }

    @Test func anAgentOfAnotherMacIsNamedWithIt() {
        let mac = PairedMac(
            name: "Laptop", fingerprint: DeviceFingerprint(spki: Data([1])), pairedAt: Self.asked)
        let question = Self.question(
            Self.grant([.observe]), client: .onMac(Self.agent, mac: mac), mac: mac.reference)
        #expect(question.agent.name == "claude-code" && question.agent.device == "Laptop")
        #expect(question.agent.identity == "signed" && question.agent.signer == "Anthropic PBC")
        #expect(question.title.contains("“claude-code” on “Laptop”"))
    }

    // MARK: - Risk

    @Test func aTapIsEnoughForWhatAnAgentDoesInsideAMachine() throws {
        let question = Self.question(Self.grant([.observe, .input], offered: [.observe, .input, .usb]))
        let quick = try #require(question.quickAllow)
        #expect(
            question.risk == .ordinary && quick.duration == .session && Set(quick.scopes ?? []) == [.observe, .input])
        #expect(question.offers(quick))
    }

    @Test(arguments: [AgentScope.execAdmin, .hostTransfer, .network, .usb, .lifecycle])
    func aScopeThatReachesFurtherIsConfirmed(_ scope: AgentScope) {
        let question = Self.question(Self.grant([.observe, scope]))
        #expect(question.risk == .confirm && question.quickAllow == nil)
    }

    @Test func aSharedFolderIsConfirmed() {
        let share = SharedFolder(name: "work", folder: URL(filePath: "/Users/me/Work"), readOnly: true)
        let question = Self.question(Self.grant([.observe], shares: [share]))
        #expect(question.risk == .confirm && question.useMachine?.shares?.first?.isReadOnly == true)
    }

    @Test func whatLeavesTheMachineIsConfirmed() throws {
        for subject in [Self.newMachines, Self.copy, Self.file, Self.delete, Self.forward, try Self.egress()] {
            #expect(Self.question(subject).risk == .confirm)
        }
    }

    @Test func useAgainIsAsRiskyAsWhatItGivesBack() {
        func risk(_ restores: [RestoredAccess]) -> RemoteQuestion.Risk {
            Self.question(Self.again, restores: restores).risk
        }
        #expect(risk([]) == .ordinary)
        #expect(risk([RestoredAccess(scopes: [.observe], duration: .session)]) == .ordinary)
        #expect(risk([RestoredAccess(scopes: [.observe], duration: .always)]) == .confirm)
        #expect(risk([RestoredAccess(scopes: [.observe])]) == .confirm)
        #expect(risk([RestoredAccess(scopes: [.network], duration: .session)]) == .confirm)
        #expect(
            risk([RestoredAccess(scopes: [.observe], folders: [.init(path: "/Users/me")], duration: .session)])
                == .confirm)
    }

    // MARK: - Answers

    @Test func onlyWhatWasOfferedCanBeAllowed() {
        let use = Self.question(Self.grant([.observe], offered: [.observe, .input]))
        func allow(_ scopes: [AgentScope]?, _ duration: GrantDuration?) -> RemoteDecision {
            RemoteDecision(isAllowed: true, scopes: scopes, duration: duration)
        }
        #expect(use.offers(.deny) && use.offers(allow([.input, .observe], .always)))
        #expect(!use.offers(allow([.usb], .session)) && !use.offers(allow([], .session)))
        #expect(!use.offers(allow([.observe], nil)) && !use.offers(allow(nil, .session)))
        #expect(!use.offers(RemoteDecision(isAllowed: false, scopes: [.observe])))

        let copy = Self.question(Self.copy)
        #expect(copy.offers(allow(nil, nil)) && copy.offers(allow(nil, .day)) && !copy.offers(allow([.observe], nil)))
        let delete = Self.question(Self.delete)
        #expect(delete.offers(allow(nil, nil)) && !delete.offers(allow(nil, .always)))
    }

    @Test(arguments: [
        #"{"isAllowed":true,"only":"this"}"#, #"{"isAllowed":true,"scopes":["everything"]}"#,
        #"{"isAllowed":true,"duration":"year"}"#, #"{"scopes":["observe"]}"#,
    ]) func aDecisionThatSaysMoreThanThisVersionKnowsIsRefused(_ json: String) {
        #expect(throws: (any Error).self) { try JSONDecoder().decode(RemoteDecision.self, from: Data(json.utf8)) }
    }

    // The length of what is sealed says nothing of the decision.
    @Test func claimsAreOfOneLength() throws {
        func length(_ decision: RemoteDecision) throws -> Int {
            try QuestionToken.payload(
                AnswerClaims(iss: "d", aud: "m", jti: "1", iat: 1, question: "q", digest: "d", decision: decision)
            ).count
        }
        #expect(
            try length(.deny)
                == length(RemoteDecision(isAllowed: true, scopes: AgentScope.allCases, duration: .always)))
    }
}
