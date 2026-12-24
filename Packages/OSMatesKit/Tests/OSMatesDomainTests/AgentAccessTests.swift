import Foundation
import OSMatesDomain
import Testing

@Suite struct AgentProfileTests {
    @Test func readOnlyObservesAndReads() {
        let allowed = AgentOperation.Kind.allCases.filter(AgentProfile.readOnly.allows)
        #expect(Set(allowed) == [.observe, .readFiles])
    }

    @Test func operatorChangesButDoesNotCreate() {
        let profile = AgentProfile.operator
        for kind: AgentOperation.Kind in [
            .input, .execute, .writeFiles, .snapshot, .revert, .start, .stop, .copy, .control, .forward,
        ] {
            #expect(profile.allows(kind))
        }
        for kind: AgentOperation.Kind in [.create, .clone, .run, .delete] {
            #expect(!profile.allows(kind))
        }
    }

    @Test func fullDoesEverything() {
        #expect(AgentOperation.Kind.allCases.allSatisfy(AgentProfile.full.allows))
    }
}

@Suite struct PermissionGrantTests {
    let now = Date(timeIntervalSince1970: 2_000_000_000)
    let owner = MachineOwner(processIdentifier: 77, startedAt: Date(timeIntervalSince1970: 1_000))
    var session: AgentSessionID { .process(owner) }
    let machine = PermissionTarget.machine(VirtualMachineID())

    func client(_ kind: AgentClient.Kind) -> AgentClient {
        AgentClient(key: "key-\(kind.rawValue)", kind: kind, name: "claude-code")
    }

    func grant(
        _ duration: GrantDuration, to kind: AgentClient.Kind = .team, on target: PermissionTarget? = nil
    ) throws -> PermissionGrant {
        try PermissionGrant(
            to: client(kind), on: target ?? machine, for: duration, session: duration > .session ? nil : session,
            at: now)
    }

    @Test func aDaysGrantAndAnAnswerForOneCallExpire() throws {
        let day = try grant(.day)
        #expect(!day.isExpired(at: now.addingTimeInterval(24 * 60 * 60 - 1)))
        #expect(day.isExpired(at: now.addingTimeInterval(24 * 60 * 60)))
        #expect(try grant(.once).isExpired(at: now.addingTimeInterval(10 * 60)))
        #expect(try grant(.always).expiresAt == nil && grant(.session).expiresAt == nil)
    }

    @Test func aSignatureThatNamesNobodyGetsLess() throws {
        for kind: AgentClient.Kind in [.adHoc, .unsigned] {
            #expect(throws: AgentAccessError.durationNotAllowed(.always, kind)) { try grant(.always, to: kind) }
            _ = try grant(.day, to: kind)
        }
        #expect(throws: AgentAccessError.durationNotAllowed(.day, .unidentified)) {
            try grant(.day, to: .unidentified)
        }
        #expect(try grant(.session, to: .unidentified).session == session)
        _ = try grant(.once, to: .unidentified)
        #expect(throws: AgentAccessError.needsSession) {
            try PermissionGrant(to: client(.team), on: machine, for: .session)
        }
        var book = PermissionBook()
        book.saw(AgentClient.unidentified(session: owner, reportedName: "Claude Code"), at: now)
        #expect(book.clients.isEmpty)
    }

    @Test func theBookKeepsWhatOutlivesASession() throws {
        let dev = VirtualMachineID()
        let targets: [PermissionTarget] = [
            .newMachines, .machine(dev), .folder(path: "/Users/me/Downloads", access: .into),
            .forward(dev, PortForward(hostPort: 8080, guestPort: 80)), .destination(dev, try EgressRule("example.com")),
            .usb(dev, USBDeviceSelector(vendorID: 0x046D, productID: 0xC52B)), .deletion(dev),
        ]
        let kept = try targets.map { try grant(.always, on: $0) }
        var book = PermissionBook(grants: kept + [try grant(.session)], taken: ["k": [dev]])
        book.saw(client(.team), at: now)

        let stored = PermissionBook.decode(try book.encoded())

        #expect(stored.grants == kept && stored.taken == book.taken && stored.clients == book.clients)
    }

    // Before 0.9 the file held scopes: the person is asked again.
    @Test(arguments: [
        #"{"version": 1, "clients": [], "grants": [{"clientKey": "k", "scopes": ["observe"]}]}"#, "{}", "no JSON", "",
    ]) func anUnknownBookGrantsNothing(_ text: String) {
        #expect(PermissionBook.decode(Data(text.utf8)) == PermissionBook())
    }

    @Test func aYesCoversTheSharesItNamed() throws {
        let folder = URL(filePath: "/Users/me/Code")
        let reading = SharedFolder(name: "Code", folder: folder, readOnly: true)
        let writing = SharedFolder(name: "Code", folder: folder)
        let read = try PermissionGrant(to: client(.team), on: machine, shares: [reading], for: .day)
        let write = try PermissionGrant(to: client(.team), on: machine, shares: [writing], for: .day)
        #expect(read.covers(reading) && !read.covers(writing))
        #expect(write.covers(reading) && write.covers(writing))
    }
}

@Suite struct AgentClientTests {
    // An app bundle's name; “claude-code” by Anthropic PBC; an ad hoc file name marked unverified; the reported name is
    // never the name.
    @Test func namesComeFromTheSignature() {
        let app = AgentClient(
            signature: CodeSignature(
                executable: "/Applications/Cursor.app/Contents/MacOS/Cursor", identifier: "com.todesktop.cursor",
                teamIdentifier: "VDXQ22DGB9", designatedRequirement: "identifier com.todesktop.cursor",
                organization: "Anysphere Inc.", bundleName: "Cursor"),
            reportedName: "Claude Code")
        #expect(app.kind == .team && app.name == "Cursor" && app.key == "identifier com.todesktop.cursor")

        let claude = AgentClient(
            signature: CodeSignature(
                executable: "/Users/me/.local/share/claude/versions/2.1.296", identifier: "com.anthropic.claude-code",
                teamIdentifier: "Q6L2SF6YDW", designatedRequirement: "identifier \"com.anthropic.claude-code\"",
                organization: "Anthropic PBC", signer: "Developer ID Application: Anthropic PBC (Q6L2SF6YDW)"),
            reportedName: "Claude Code")
        #expect(claude.displayName == "“claude-code” by Anthropic PBC")
        #expect(claude.reportedLine(in: .english) == "Calls itself \"Claude Code\".")

        let runner = AgentClient(
            signature: CodeSignature(
                executable: "/Applications/Xcode.app/Contents/Developer/usr/bin/swiftpm-testing-helper",
                identifier: "swiftpm-testing-helper", isAdHoc: true, codeDirectoryHash: "abc123"),
            reportedName: "Codex")
        #expect(runner.kind == .adHoc && runner.key == "cdhash:abc123")
        #expect(runner.displayName == "“swiftpm-testing-helper” (unverified)")

        let unsigned = AgentClient(signature: CodeSignature(executable: "/usr/local/bin/agent", isSigned: false))
        #expect(unsigned.kind == .unsigned && unsigned.key == "path:/usr/local/bin/agent")
        #expect(!unsigned.displayName.contains("Claude"))
    }

    @Test func aReportedNameIsEscaped() {
        let client = AgentClient(key: "k", kind: .team, name: "x", reportedName: "Claude\u{202E}edoC")
        #expect(client.reportedLine(in: .english)?.contains("\u{202E}") == false)
        let named = AgentClient(key: "k", kind: .team, name: "x\u{202E}\u{7}", organization: "Y\nZ")
        #expect(!named.displayName.contains("\u{202E}") && !GuestText.hasControlCharacters(named.displayName))
    }
}

@Suite struct ApprovalTests {
    @Test func idFormat() {
        let id = ApprovalID()
        #expect(id.description.hasPrefix("apr-") && id.description.count == 16)
        #expect(ApprovalID(id.description) == id)
        #expect(ApprovalID("apr-0123456789AB") == nil)
        #expect(ApprovalID("job-0123456789ab") == nil)
        #expect(ApprovalID("apr-012345678\u{FF19}ab") == nil, "a fullwidth 9")
        #expect(ApprovalID("apr-012345678\u{FF19}") == nil, "a fullwidth 9 in 16 bytes")
    }

    static let claude = AgentClient(
        key: #"identifier "com.anthropic.claude-code""#, kind: .team, name: "claude-code",
        organization: "Anthropic PBC")
    static let dev = VirtualMachineID()

    func question(_ subject: ApprovalSubject, by client: AgentClient = Self.claude) -> ApprovalRequest {
        ApprovalRequest(sequence: 1, client: client, subject: subject, createdAt: .now)
    }

    static func subjects() throws -> [ApprovalSubject] {
        [
            .newMachines, .machine(dev, name: "dev", shares: []),
            .folder(path: "/Users/me/My Code", access: .from), .folder(path: "/Users/me/out", access: .into),
            .file(path: "/Users/me/notes.txt", access: .from), .file(path: "/Users/me/.zshrc", access: .into),
            .folder(path: "/Users/me", access: .from, onlyOnce: true),
            .forward(
                dev, name: "dev",
                forwards: [
                    PortForward(hostPort: 8080, guestPort: 80),
                    PortForward(transport: .udp, hostPort: 15353, guestPort: 53),
                ]),
            .destination(dev, name: "dev", rule: try EgressRule("example.com"), reason: "need it\u{202E}"),
            .usb(dev, name: "dev", device: USBDeviceKey(vendorID: 0x046D, productID: 0xC52B, name: "Receiver")),
            .deleteMachine(dev, name: "dev", snapshots: 2),
        ]
    }

    @Test func eachQuestionSaysWhatAYesMeans() throws {
        let agent = "“claude-code” by Anthropic PBC"
        let shown = try Self.subjects().map { question($0) }
        #expect(
            shown.map { $0.title(in: .english) } == [
                "Let \(agent) make virtual machines?", "Let \(agent) use “dev”?",
                "Let \(agent) copy files from “My Code”?", "Let \(agent) copy files into “out”?",
                "Let \(agent) copy “notes.txt” from your Mac?", "Let \(agent) write “.zshrc” on your Mac?",
                "Let \(agent) copy files from “me”?",
                "Let \(agent) forward 2 ports of your Mac to “dev”?", "Let \(agent) connect “dev” to example.com?",
                "Let \(agent) attach “Receiver” to “dev”?", "Delete “dev”?",
            ])
        #expect(
            shown.map(\.durations) == [
                [.always, .session], [.always, .session], [.always, .once], [.always, .once], [.once], [.once],
                [.once], [.once], [.once], [.once], [.once],
            ])
        let details = shown.map { $0.detail(in: .english) }
        #expect(details[2].contains("/Users/me/My Code"))
        #expect(details[4...6] == ["/Users/me/notes.txt", "/Users/me/.zshrc", "/Users/me"])
        #expect(details[7].contains("8080\u{A0}→\u{A0}80") && details[7].contains("15353 (udp)\u{A0}→\u{A0}53"))
        #expect(details[8] == "Its reason: “need it\\u{202e}”", "the model's words, escaped")
        #expect(details[10].contains(agent) && details[10].contains("every snapshot (2)"))
    }

    @Test func theModelsPathStaysOneLine() {
        let path = "/Users/me/a\nAlways allow\u{202E}"
        for shown in [question(.folder(path: path, access: .from)), question(.file(path: path, access: .into))] {
            for text in [shown.title(in: .english), shown.detail(in: .english)] {
                #expect(!text.contains("\n") && !text.contains("\u{202E}"))
            }
        }
    }

    @Test func eachQuestionCrossesAsItIs() throws {
        for subject in try Self.subjects() {
            let data = try JSONEncoder().encode(question(subject))
            #expect(try JSONDecoder().decode(ApprovalRequest.self, from: data).subject == subject)
        }
    }

    // The audit trail writes a grant's target as `osmates agents allow` takes it.
    @Test func eachTargetReadsAsAgentsAllowTakesIt() throws {
        let vm = ["--vm", Self.dev.description]
        #expect(
            try Self.subjects().flatMap(\.targets).map(\.arguments) == [
                ["--new-machines"], vm, ["--copy-from", "/Users/me/My Code"], ["--copy-into", "/Users/me/out"],
                ["--copy-from", "/Users/me/notes.txt"], ["--copy-into", "/Users/me/.zshrc"],
                ["--copy-from", "/Users/me"], vm + ["--forward", "8080:80"], vm + ["--forward", "15353:53/udp"],
                vm + ["--destination", "example.com"], vm + ["--usb", "046d:c52b"], vm + ["--delete"],
            ])
    }
}
