import Foundation
import OSMatesApplication
import OSMatesDomain
import OSMatesExpectations
import OSMatesMCP
import OSMatesTesting
import Synchronization
import Testing

// The names clients gave.
final class Reported: Sendable {
    let names = Mutex<[String]>([])
}

// The session's side of the questions, which records each wait and answers it at once instead of after its time.
final class Waits: AgentAccessService, Sendable {
    struct Wait: Equatable {
        var question: ApprovalID
        var length: Duration
        var keepsOpen: Bool
    }

    let gate: AgentGate
    let all = Mutex<[Wait]>([])
    // Runs in each wait, such as the person's answer.
    let during = Mutex<Action>(Action())

    struct Action {
        var run: @Sendable (ApprovalID) async throws -> Void = { _ in }
    }

    init(_ gate: AgentGate) {
        self.gate = gate
    }

    func answering(_ body: @escaping @Sendable (ApprovalID) async throws -> Void) {
        during.withLock { $0.run = body }
    }

    func waitForApproval(_ id: ApprovalID, waiting wait: Duration, keepingOpen: Bool) async throws -> Bool {
        all.withLock { $0.append(Wait(question: id, length: wait, keepsOpen: keepingOpen)) }
        try await during.withLock { $0.run }(id)
        return try await gate.waitForApproval(id, waiting: .zero, keepingOpen: keepingOpen)
    }

    func machineAccess() async throws -> [VirtualMachineID: MachineAccess] {
        try await gate.machineAccess()
    }

    func permissions() async throws -> AgentPermissions { try await gate.permissions() }
    func grant(_ request: GrantRequest) async throws -> PermissionGrant { try await gate.grant(request) }
    func revoke(_ request: RevokeRequest) async throws -> Int { try await gate.revoke(request) }
    func approvals(after sequence: UInt64?, waiting wait: Duration) async throws -> [ApprovalRequest] {
        try await gate.approvals(after: sequence, waiting: wait)
    }
    func answer(_ id: ApprovalID, with answer: ApprovalAnswer) async throws { try await gate.answer(id, with: answer) }
}

// osmates mcp in front of an agent's session: questions go to the person on the Mac, never answered in the client
// (ADR-0282).
struct GatedHarness {
    let client = Client()
    let server: MCPServer
    let access: AgentAccess
    let gate: AgentGate
    let supervisor: VirtualMachineSupervisor
    let jobs: JobQueue
    let reported = Reported()
    let waits: Waits

    init(
        profile: AgentProfile = .full
    ) async throws {
        let store = FakeMachineStore()
        let processes = FakeProcessMonitor()
        let identities = FakeCodeIdentity()
        let files = FakeHostFileSystem()
        let library = MachineLibrary.fake(store: store)
        access = AgentAccess(
            store: FakePermissionStore(), identities: identities, processes: processes,
            presenter: FakeApprovalPresenter(), files: files, library: library,
            commandLineIdentifier: FakeCodeIdentity.commandLineIdentifier,
            timing: AgentAccess.Timing(poll: .milliseconds(10)))
        supervisor = VirtualMachineSupervisor(
            networks: FakeNetworkProvider(), launcher: FakeWorkerLauncher(), library: library,
            hostNetwork: FakeHostNetwork(), processes: processes,
            access: access, processIdentifier: 1, version: "1")
        let queue = JobQueue(service: supervisor, output: FakeJobOutputStore(), host: files)
        jobs = queue
        processes.run(300, startedAt: Date(timeIntervalSince1970: 300), parent: 1)
        processes.run(500, startedAt: Date(timeIntervalSince1970: 500), parent: 300)
        identities.sign(
            try #require(processes.owner(300)),
            as: FakeCodeIdentity.team(
                "/usr/local/bin/claude", identifier: "com.anthropic.claude-code", team: "Q6L2SF6YDW",
                organization: "Anthropic PBC"))
        identities.sign(try #require(processes.owner(500)), as: FakeCodeIdentity.commandLine)
        let session = try await access.openSession(
            AgentSessionHello(processIdentifier: 500, kind: .mcp(profile: profile, reportedName: nil))
        ).session
        let gate = AgentGate(session: session, supervisor: supervisor, queue: queue, access: access, files: files)
        self.gate = gate
        waits = Waits(gate)
        _ = try await supervisor.createMachine(
            MachineRequest(name: "dev", image: "debian-13", cpuCount: 2, memorySize: 2 << 30, diskSize: 8 << 30))
        let client = client
        let reported = reported
        server = MCPServer(
            toolbox: VirtualMachineToolbox(
                service: gate, jobs: gate, access: waits, recognizer: FakeTextRecognizer(), profile: profile,
                macName: "Studio", openFile: { _ in throw CancellationError() },
                openSource: { _ in throw CancellationError() }),
            name: "osmates", version: "1.0", instructions: "Test server.",
            clientName: { name in reported.names.withLock { $0.append(name) } }, send: { await client.send($0) })
    }

    static func meta(_ name: String = "claude-code", progress: Bool = false) -> JSONValue {
        var meta: [String: JSONValue] = [
            "io.modelcontextprotocol/protocolVersion": "2026-07-28",
            "io.modelcontextprotocol/clientCapabilities": [:],
            "io.modelcontextprotocol/clientInfo": ["name": .string(name), "version": "1"],
        ]
        meta["progressToken"] = progress ? "p" : nil
        return .object(meta)
    }

    func request(_ id: Int, _ method: String, _ params: JSONValue) async throws -> JSONValue {
        let message: JSONValue = [
            "jsonrpc": "2.0", "id": .number(Double(id)), "method": .string(method), "params": params,
        ]
        await client.asked(message)
        await server.receive(try JSONEncoder().encode(message))
        return try await client.response(to: id)
    }

    func call(_ id: Int, _ name: String, _ arguments: JSONValue, meta: JSONValue = Self.meta()) async throws
        -> JSONValue
    {
        try #require(
            try await request(id, "tools/call", ["name": .string(name), "arguments": arguments, "_meta": meta])[
                "result"])
    }

    // The person says yes to each question while the call waits.
    func allowEverything() {
        let access = access
        waits.answering { id in
            let question = try #require(
                try await access.approvals(after: nil, waiting: .zero).first { $0.id == id && $0.state == .pending })
            try await access.answer(id, with: .allow(try #require(question.durations.last)))
        }
    }

    func allowUse() async throws {
        let dev = try await supervisor.info(of: "dev").status.id
        _ = try await PersonAccess(access, machines: supervisor).grant(
            GrantRequest(client: "claude-code", target: .machine(dev), duration: .day))
    }

    func openQuestion() async throws -> ApprovalRequest {
        try #require(try await access.approvals(after: nil, waiting: .zero).first { $0.state == .pending })
    }
}

@Suite(.timeLimit(.minutes(1))) struct MCPApprovalTests {
    static let waiting: JSONValue = "Waiting for you to allow this in OSMates on “Studio”"

    @Test func aCallWaitsForItsAnswersThenRunsOnce() async throws {
        let harness = try await GatedHarness()
        harness.allowEverything()

        let result = try await harness.call(
            1, "vm_forward", ["vm": "dev", "add": ["18080:80"]], meta: GatedHarness.meta(progress: true))

        #expect(result["resultType"] == "complete" && result["isError"] == nil, "\(result)")
        let asked = harness.waits.all.withLock { $0 }
        #expect(Set(asked.map(\.question)).count == 2, "the machine, then the port")
        let progress = await harness.client.notifications("notifications/progress").map { $0["params"] }
        #expect(progress.count == 2 && progress.allSatisfy { $0?["message"] == Self.waiting })
        #expect(try await harness.supervisor.info(of: "dev").configuration?.forwards?.map(\.hostPort) == [18080])
        // The port's answer was for that call.
        #expect(try await harness.access.permissions().grants.count == 1)
    }

    // The clients' own limits, which their names tell (ADR-0282).
    @Test(arguments: [
        ("claude-code", 600), ("Visual Studio Code", 600), ("opencode", 600), ("gemini-cli-mcp-client", 540),
        ("codex-mcp-client", 240), ("claude-ai", 200), ("something", 45),
    ]) func theWaitEndsBeforeTheClientsLimit(_ name: String, seconds: Int) async throws {
        let harness = try await GatedHarness()

        let result = try await harness.call(1, "vm_info", ["vm": "dev"], meta: GatedHarness.meta(name))

        #expect(result["isError"] == true)
        let error = try #require(result["structuredContent"]?["error"])
        #expect(error["code"] == "approvalPending" && error["kind"] == "temporary")
        let waits = harness.waits.all.withLock { $0 }
        #expect(waits.map(\.length).reduce(.zero, +) == .seconds(seconds))
        #expect(waits.map(\.keepsOpen) == Array(repeating: false, count: waits.count - 1) + [true])
        // Nothing ran, the question stays, and the same call waits on.
        let question = try await harness.openQuestion()
        harness.allowEverything()
        #expect(try await harness.call(2, "vm_info", ["vm": "dev"])["isError"] == nil)
        #expect(harness.waits.all.withLock { $0.last?.question } == question.id)
    }

    @Test func aLegacyClientsNameSetsItsWait() async throws {
        let harness = try await GatedHarness()
        _ = try await harness.request(
            1, "initialize",
            ["protocolVersion": "2025-11-25", "capabilities": [:], "clientInfo": ["name": "codex-mcp-client"]])

        let response = try await harness.request(2, "tools/call", ["name": "vm_info", "arguments": ["vm": "dev"]])

        #expect(response["error"] == nil && response["result"]?["isError"] == true)
        #expect(harness.waits.all.withLock { $0.count } == 48)
        #expect(await harness.client.notifications("notifications/progress").isEmpty, "it asked for none")
    }

    // Cancelled as the person allows it: the call ends unanswered and nothing ran.
    @Test func aCancelledCallRunsNothing() async throws {
        let harness = try await GatedHarness()
        let access = harness.access
        let server = harness.server
        let answered = Mutex(false)
        harness.waits.answering { id in
            let cancel: JSONValue = [
                "jsonrpc": "2.0", "method": "notifications/cancelled", "params": ["requestId": 1],
            ]
            await server.receive(try JSONEncoder().encode(cancel))
            try await access.answer(id, with: .allow(.always))
            answered.withLock { $0 = true }
        }
        let message: JSONValue = [
            "jsonrpc": "2.0", "id": 1, "method": "tools/call",
            "params": [
                "name": "vm_rename", "arguments": ["vm": "dev", "name": "work"], "_meta": GatedHarness.meta(),
            ],
        ]
        await server.receive(try JSONEncoder().encode(message))
        try await eventually(every: .milliseconds(5)) { answered.withLock { $0 } }
        // A call after it sees what the first left.
        harness.waits.answering { _ in }
        let listed = try await harness.call(2, "vm_list", ["include_stopped": true])

        #expect(listed["content"]?.arrayValue?.first?["text"]?.stringValue?.contains("dev (") == true)
        #expect(await harness.client.sent.allSatisfy { $0["id"] != 1 || $0["method"] != nil })
    }

    @Test func refusesArgumentsBeforeAskingThePerson() async throws {
        let harness = try await GatedHarness()
        let least = ResourceLimits(of: try #require(MachineTemplate.named("debian-13")), host: .fake)
        let calls: [(String, JSONValue, String)] = [
            (
                "vm_create", ["name": "box", "cpus": 0],
                MachineRequestProblem(.cpuCount, .tooFewCPUs(minimum: least.cpuCounts.lowerBound)).description
            ),
            ("vm_create", ["name": "Box/1"], MachineRequestProblem(.name, .name(.separator)).description),
            (
                "vm_snapshot", ["vm": "dev", "name": "", "include_memory": true],
                SnapshotError.invalidName("").description
            ),
            (
                "vm_clone", ["source": "dev", "name": "Box/1"],
                MachineConfigurationError.invalidName("Box/1", .separator).description
            ),
        ]

        for (id, (tool, arguments, refusal)) in calls.enumerated() {
            let result = try await harness.call(id + 1, tool, arguments)
            #expect(result["resultType"] == "complete" && result["isError"] == true, "\(tool)")
            #expect(result["content"]?.arrayValue?.first?["text"]?.stringValue == refusal)
        }
        #expect(try await harness.access.approvals(after: nil, waiting: .zero).isEmpty)
        #expect(try await harness.jobs.jobs().isEmpty)
    }

    @Test func refusesGuestArgumentsBeforeAskingThePerson() async throws {
        let harness = try await GatedHarness()
        let dev = try #require(try await harness.supervisor.info(of: "dev").configuration)
        _ = try await harness.supervisor.startMachine(named: "dev")
        _ = try await harness.supervisor.checkIn(dev.id, worker: 7, control: FakeMachineControl())
        try await harness.supervisor.report(.running, detail: nil, for: dev.id)
        let relative = GuestRequestError.relativePath("a.txt").description
        let text = String(repeating: "a", count: ClipboardLimits.maximumText + 1)
        let calls: [(String, JSONValue, String)] = [
            ("vm_exec", ["vm": "dev", "argv": ["true"], "user": ""], GuestRequestError.emptyUser.description),
            (
                "vm_run",
                ["source": "dev", "argv": ["true"], "copy_in": [["host_path": "/tmp/a", "guest_path": "a.txt"]]],
                relative
            ),
            (
                "vm_run",
                ["source": "dev", "argv": ["true"], "workspace": ["host_path": "/tmp/w", "guest_path": "w"]],
                WorkspaceError.invalidGuestPath("w").description
            ),
            (
                "vm_workspace_push", ["vm": "dev", "host_path": "/tmp/w", "guest_path": "w"],
                WorkspaceError.invalidGuestPath("w").description
            ),
            ("vm_push", ["vm": "dev", "host_path": "/tmp/a", "guest_path": "a.txt"], relative),
            ("vm_pull", ["vm": "dev", "guest_path": "a.txt", "host_path": "/tmp/a"], relative),
            ("vm_read_file", ["vm": "dev", "path": "a.txt"], relative),
            ("vm_write_file", ["vm": "dev", "path": "a.txt", "content": "a"], relative),
            (
                "vm_write_clipboard", ["vm": "dev", "text": .string(text)],
                ClipboardError.textTooLarge(bytes: text.utf8.count).description
            ),
            (
                "vm_forward", ["vm": "dev", "add": ["8080:80", "8080:81"]],
                PortForwardError.namedTwice(PortForward.Key(hostPort: 8080)).description
            ),
            ("vm_logs", ["vm": "dev", "max_bytes": 0], "max_bytes must be between 1 and 32768."),
        ]

        for (id, (tool, arguments, refusal)) in calls.enumerated() {
            let result = try await harness.call(id + 1, tool, arguments)
            #expect(result["content"]?.arrayValue?.first?["text"]?.stringValue == refusal, "\(tool)")
        }
        #expect(try await harness.access.approvals(after: nil, waiting: .zero).isEmpty)
        #expect(try await harness.jobs.jobs().isEmpty)
    }

    // What a client reads once its wait is over, with what a run nobody watches needs.
    @Test func dontAllowFailsTheCallWithItsCode() async throws {
        let harness = try await GatedHarness()
        let access = harness.access
        harness.waits.answering { try await access.answer($0, with: .deny) }

        let result = try await harness.call(1, "vm_info", ["vm": "dev"])

        let error = try #require(result["structuredContent"]?["error"])
        #expect(result["isError"] == true && error["code"] == "approvalRefused" && error["kind"] == "failed")
        #expect(harness.waits.all.withLock { $0.count } == 1)
    }

    @Test func capturesClientInfo() async throws {
        let harness = try await GatedHarness()
        _ = try await harness.request(
            1, "initialize", ["protocolVersion": "2025-11-25", "capabilities": [:], "clientInfo": ["name": "Codex"]])
        _ = try await harness.call(2, "vm_list", [:], meta: GatedHarness.meta("Claude Code"))

        #expect(harness.reported.names.withLock { $0 } == ["Codex", "Claude Code"])
    }

    @Test func controlAcquireAndRelease() async throws {
        let harness = try await GatedHarness()
        try await harness.allowUse()

        let acquired = try await harness.call(1, "control_acquire", ["vm": "dev", "minutes": 5])
        #expect(acquired["isError"] == nil)
        #expect(try await harness.supervisor.info(of: "dev").control?.length == 5)

        let released = try await harness.call(2, "control_release", ["vm": "dev"])
        #expect(released["isError"] == nil && released["structuredContent"] == ["vm": "dev"])
        #expect(try await harness.supervisor.info(of: "dev").control == nil)
    }

    // osmatesd makes the session's process the owner of a clone bound to it (ADR-0143).
    @Test func aBoundCloneBelongsToThisSession() async throws {
        let harness = try await GatedHarness()
        harness.allowEverything()

        let result = try await harness.call(
            1, "vm_clone", ["source": "dev", "name": "scratch", "ephemeral": true, "bind_to_session": true])

        #expect(result["isError"] == nil, "\(result)")
        #expect(result["structuredContent"]?["owner"]?["processIdentifier"] == 500)
        #expect(
            result["content"]?.arrayValue?.first?["text"]?.stringValue?.contains("It stops when this session ends.")
                == true)
    }

    @Test func listShowsThisClientsAccess() async throws {
        let harness = try await GatedHarness()

        let result = try await harness.call(1, "vm_list", ["include_stopped": true])

        let text = try #require(result["content"]?.arrayValue?.first?["text"]?.stringValue)
        #expect(text.contains("dev (") && text.contains("your first use asks the person on the Mac"))
    }

    @Test func rendersEachDenialWithItsNextStep() {
        let ticket = ApprovalTicket(id: ApprovalID(), summary: "Let “codex” use “dev”?", expiresAt: .now)
        let texts = [
            ServiceError.approvalPending(ticket).description,
            ServiceError.approvalRefused("Let “codex” use “dev”?", until: .now).description,
            ServiceError.controlHeld(by: "“codex”", until: .now).description,
            ServiceError.controlPausedByPerson(machine: "dev", since: .now, interruptedInput: false).description,
            ServiceError.notPermitted(PermissionDenial(operation: "typing into dev", reason: .profile(.readOnly)))
                .description,
            ServiceError.notPermitted(PermissionDenial(operation: "Setting a password", reason: .personOnly))
                .description,
        ]
        #expect(texts[0].localizedCaseInsensitiveContains("call again"))
        #expect(texts[1].localizedCaseInsensitiveContains("person"))
        #expect(texts[2].contains("control_acquire"))
        #expect(texts[3].contains("until they choose Resume Agent"))
        #expect(texts[4].contains("profile, read-only,"))
        #expect(texts[5].contains("for the person only"))
    }

    @Test func profilesFilterByOperationKinds() async throws {
        let harness = try await GatedHarness(profile: .operator)
        let tools = try #require(
            try await harness.request(1, "tools/list", ["_meta": GatedHarness.meta()])["result"]?["tools"]?
                .arrayValue)
        let names = Set(tools.compactMap { $0["name"]?.stringValue })
        #expect(names.contains("control_acquire") && names.contains("vm_exec"))
        #expect(!names.contains("vm_create") && !names.contains("vm_delete"))
    }
}
