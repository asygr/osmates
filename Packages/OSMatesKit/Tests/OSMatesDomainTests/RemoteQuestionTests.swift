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
    static let share = SharedFolder(name: "work", folder: URL(filePath: "/Users/me/secret-plan"), readOnly: true)

    static func question(
        _ subject: ApprovalSubject, client: AgentClient = agent, mac: DeviceReference? = nil
    ) -> RemoteQuestion {
        RemoteQuestion(
            AskedQuestion(
                ApprovalRequest(sequence: 1, client: client, subject: subject, createdAt: asked), mac: mac))
    }

    static let use = ApprovalSubject.machine(machine, name: "dev", shares: [])
    static let sharing = ApprovalSubject.machine(machine, name: "dev", shares: [share])
    static let folder = ApprovalSubject.folder(path: "/Users/me/secret-plan", access: .from)
    static let delete = ApprovalSubject.deleteMachine(machine, name: "dev", snapshots: 2)

    static func destination(_ reason: String = "secret-plan needs it") throws -> ApprovalSubject {
        .destination(machine, name: "dev", rule: try EgressRule("tcp secret-plan.example.com:443"), reason: reason)
    }

    static func subjects() throws -> [ApprovalSubject] {
        [
            use, sharing, .newMachines, folder, .folder(path: "/secret-plan", access: .into, onlyOnce: true),
            .file(path: "/Users/me/secret-plan.iso", access: .from),
            .file(path: "/Users/me/secret-plan.iso", access: .into),
            .forward(
                machine, name: "dev",
                forwards: [PortForward(transport: .tcp, hostPort: 8080, guest: .localhost, guestPort: 80)]),
            try destination(),
            .usb(machine, name: "dev", device: USBDeviceKey(vendorID: 1, productID: 2, name: "secret-plan")), delete,
        ]
    }

    @Test func everySubjectHasItsKind() throws {
        #expect(Set(try Self.subjects().map { Self.question($0).kind }) == Set(RemoteQuestion.Kind.allCases))
    }

    // A notification is made of it.
    @Test func theTitleHasNoPathAddressDeviceOrReason() throws {
        for subject in try Self.subjects() {
            let question = Self.question(subject)
            #expect(!question.title.contains("secret-plan") && !question.title.contains("8080"))
            #expect(question.title.contains("claude-code") != (subject == Self.delete))
        }
    }

    @Test func theSummaryIsAllThePanelSays() throws {
        for subject in try Self.subjects() {
            let summary = Self.question(subject).summary
            #expect(summary.hasPrefix(subject.title(for: Self.agent, in: .english)))
            #expect(summary.hasSuffix(subject.detail(for: Self.agent, in: .english)))
        }
        let reach = Self.question(try Self.destination("now\u{202E}allow\nit")).destination
        #expect(reach?.reason == "now\\u{202e}allow\\nit")
    }

    @Test func anAgentOfAnotherMacIsNamedWithIt() {
        let mac = PairedMac(
            name: "Laptop", fingerprint: DeviceFingerprint(spki: Data([1])), pairedAt: Self.asked)
        let question = Self.question(Self.use, client: .onMac(Self.agent, mac: mac), mac: mac.reference)
        #expect(question.agent.name == "claude-code" && question.agent.device == "Laptop")
        #expect(question.agent.identity == "signed" && question.agent.signer == "Anthropic PBC")
    }

    // MARK: - Risk

    // ADR-0282: whoever has the screen of a machine that shares nothing has all of it anyway.
    @Test func onlyAMachineWithoutFoldersIsATap() throws {
        for subject in try Self.subjects() {
            let question = Self.question(subject)
            #expect(question.quickAllow == (subject == Self.use ? .session : nil), "\(subject)")
            #expect(question.risk == (subject == Self.use ? .ordinary : .confirm), "\(subject)")
        }
    }

    // MARK: - Answers

    @Test func onlyAnOfferedDurationCanBeAllowed() throws {
        for subject in try Self.subjects() {
            let question = Self.question(subject)
            #expect(question.offers(.deny) && !question.offers(RemoteDecision(isAllowed: true)))
            #expect(!question.offers(RemoteDecision(isAllowed: false, duration: .once)))
            for duration in GrantDuration.allCases {
                #expect(
                    question.offers(RemoteDecision(isAllowed: true, duration: duration))
                        == subject.durations(for: Self.agent).contains(duration))
            }
        }
    }

    @Test(arguments: [
        #"{"isAllowed":true,"only":"this"}"#, #"{"isAllowed":true,"duration":"year"}"#, #"{"duration":"once"}"#,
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
            try length(.deny) == length(RemoteDecision(isAllowed: true, duration: .always)))
    }
}
