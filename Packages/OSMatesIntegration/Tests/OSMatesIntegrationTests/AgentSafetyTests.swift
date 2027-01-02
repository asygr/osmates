import AppKit
import Foundation
import OSMatesDomain
import OSMatesPlatform
import Testing

// Pressing the sheet needs Accessibility, and the pause test clicks for real: only a person at an idle Mac runs them.
extension IntegrationTests {
    @Suite(.serialized) struct AgentSafety {
        let environment = IntegrationEnvironment.current
        static let worker = "com.osmates.OSMates.Worker"

        // A library machine with a screen, which has snapshots, running with its agent.
        func machine(_ prefix: String, in environment: IntegrationEnvironment) throws -> String {
            let name = "\(prefix)-\(UUID().uuidString.prefix(6).lowercased())"
            try environment.run(
                environment.cli, "vm", "create", name, "--memory", "2G", "--disk", "8G", "--user", "osmates",
                "--display", "1280x800")
            try environment.run(environment.cli, "vm", "start", name, "--wait", "agent")
            return name
        }

        func text(_ result: [String: Any]) -> String {
            MCPSession.text(of: result)
        }

        func revoke(_ environment: IntegrationEnvironment) {
            _ = try? environment.run(environment.cli, "agents", "revoke", IntegrationEnvironment.runner)
        }

        // The panel names the runner by its signature; its first choice for an ad hoc program is 24 hours.
        @Test(.enabled(if: Accessibility.isTrusted), .timeLimit(.minutes(10)))
        func aNewClientIsAskedOnTheMac() async throws {
            let environment = try #require(environment)
            let name = try machine("safety-ask", in: environment)
            defer { environment.remove(name) }
            revoke(environment)
            let session = try MCPSession(environment: environment, machine: name, allowing: false)
            defer { session.close() }
            let replies = QuestionReplies()
            let signature = try SystemCodeIdentity(processes: SystemProcessMonitor())
                .signature(ofExecutable: IntegrationEnvironment.runner)
            let runner = AgentClient(signature: signature)
            let asksForMachine = { @Sendable (subject: ApprovalSubject) in
                if case .machine(_, name, _) = subject { true } else { false }
            }

            let capturing = Task {
                let reply = try replies.call(session, "screen_capture", ["vm": name, "max_long_edge": 256])
                return (failed: reply["isError"] != nil, text: text(reply))
            }
            let window = try #require(try await environment.question(replies: replies, matching: asksForMachine))
            #expect(window.question.client.name == runner.name)
            #expect(window.question.durations.first == .day)
            #expect(try await window.press("question.allow"))
            let captured = try await capturing.value
            #expect(!captured.failed, "\(captured.text)")
            let changed = try replies.call(session, "vm_exec", ["vm": name, "argv": ["true"]])
            #expect(changed["isError"] == nil, "one yes covers the machine: \(text(changed))")

            revoke(environment)
            let asking = Task {
                text(try replies.call(session, "screen_capture", ["vm": name, "max_long_edge": 256]))
            }
            let denied = try #require(try await environment.question(replies: replies, matching: asksForMachine))
            #expect(try await denied.press("question.deny"))
            #expect(try await asking.value.contains("Don't Allow"))
            let refused = try replies.call(session, "screen_capture", ["vm": name, "max_long_edge": 256])
            #expect(text(refused).contains("Don't Allow"), "\(text(refused))")
            #expect(try await denied.isGone())
        }

        @Test(.enabled(if: Accessibility.isTrusted), .timeLimit(.minutes(10)))
        func copiesAskOnceForAFolder() async throws {
            let environment = try #require(environment)
            let name = try machine("safety-copy", in: environment)
            defer { environment.remove(name) }
            revoke(environment)
            // Not in the work directory: a yes for a folder below one whose name starts with a dot is for one copy.
            let made = FileManager.default.temporaryDirectory.appending(
                path: "safety-copies-\(UUID().uuidString)", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: made, withIntermediateDirectories: true)
            let folder = URL(
                filePath: try #require(made.resourceValues(forKeys: [.canonicalPathKey]).canonicalPath),
                directoryHint: .isDirectory)
            defer { try? FileManager.default.removeItem(at: folder) }
            let session = try MCPSession(environment: environment, machine: name)
            defer { session.close() }
            let replies = QuestionReplies()
            let pull = { @Sendable (file: String) throws -> [String: Any] in
                try replies.call(
                    session,
                    "vm_pull",
                    [
                        "vm": name, "guest_path": "/etc/hostname", "host_path": folder.appending(path: file).path,
                        "wait_seconds": 30,
                    ])
            }

            let first = Task { try pull("one.txt")["isError"] == nil }
            let window = try #require(
                try await environment.question(replies: replies) {
                    if case .folder(let path, .into, _) = $0 {
                        path == folder.path(percentEncoded: false) || path == folder.path
                    } else {
                        false
                    }
                })
            #expect(try await window.press("question.allow"))
            #expect(try await first.value)

            let second = try pull("two.txt")
            #expect(second["isError"] == nil, "the folder is answered: \(text(second))")
        }

        // Runs with the command line alone: the snapshot a session starts with, and Undo Agent Session.
        @Test(.timeLimit(.minutes(10))) func theFirstChangeTakesASessionSnapshot() async throws {
            let environment = try #require(environment)
            let name = try machine("safety-undo", in: environment)
            defer { environment.remove(name) }
            let session = try MCPSession(environment: environment, machine: name)
            defer { session.close() }

            let made = try session.call("vm_exec", ["vm": name, "argv": ["touch", "/root/agent-was-here"]])
            #expect(text(made).contains("status 0"), "\(text(made))")
            let snapshots = try environment.run(environment.cli, "snapshot", "list", name)
            #expect(snapshots.contains("Before "), "\(snapshots)")
            _ = try session.call("control_release", ["vm": name])
            _ = try session.call("vm_exec", ["vm": name, "argv": ["true"]])
            let again = try environment.run(environment.cli, "snapshot", "list", name)
            #expect(
                again.components(separatedBy: "Before ").count == snapshots.components(separatedBy: "Before ").count)

            let undone = try environment.run(environment.cli, "vm", "undo-session", name, "--yes")

            #expect(
                try await environment.eventually(timeout: .seconds(120)) {
                    (try? environment.exec(name, ["test", "-e", "/root/agent-was-here"]))?.exitCode == 1
                })
            // ADR-0079: the machine as the agent left it is saved first.
            #expect(undone.contains("The machine as it was is snapshot \"Before undoing "), "\(undone)")
            let next = try session.call("vm_exec", ["vm": name, "argv": ["true"], "wait_seconds": 0])
            #expect(text(next).contains("asks the person"), "\(text(next))")
        }

        // Two agent inputs, then the person's click in the display: the next input waits for them.
        @Test(.enabled(if: Accessibility.isTrusted), .timeLimit(.minutes(10)))
        func touchingTheWindowPausesTheAgent() async throws {
            let environment = try #require(environment)
            let name = try machine("safety-pause", in: environment)
            defer { environment.remove(name) }
            let session = try MCPSession(environment: environment, machine: name)
            defer { session.close() }
            let keys: [String: Any] = ["vm": name, "actions": [["action": "key", "text": "shift"]]]
            #expect(try session.call("input_actions", keys)["isError"] == nil)
            #expect(try session.call("input_actions", keys)["isError"] == nil)
            #expect(!(try environment.run(environment.cli, "vm", "events", name)).contains("is paused"))

            // A machine started from the command line shows its window without taking the focus, so behind another app's.
            let accessory = try #require(try await Accessibility.waitForElement("control.accessory", in: Self.worker))
            #expect(Accessibility.bringForward(Self.worker))
            let display = try #require(Accessibility.frame(of: accessory))
            // Off the middle of the screen, where macOS puts its own alerts.
            let point = CGPoint(x: display.minX + display.width / 8, y: display.maxY + 80)
            let worker = try #require(
                NSRunningApplication.runningApplications(withBundleIdentifier: Self.worker).first)
            try #require(
                try await environment.eventually(timeout: .seconds(10)) {
                    Accessibility.windowOwner(at: point) == worker.processIdentifier
                }, "another window is in front of the machine's")
            Accessibility.click(at: point)

            let refused = try session.call("input_actions", keys)
            #expect(text(refused).contains("took control"), "\(text(refused))")
            let resume = try #require(try await Accessibility.waitForElement("control.resume", in: Self.worker))
            #expect(Accessibility.press(resume))
            #expect(try session.call("input_actions", keys)["isError"] == nil)
            #expect(try session.call("input_actions", keys)["isError"] == nil)
        }

        @Test(.enabled(if: Accessibility.isTrusted), .timeLimit(.minutes(10)))
        func theAccessoryKeepsTheDisplaySize() async throws {
            let environment = try #require(environment)
            let name = try machine("safety-size", in: environment)
            defer { environment.remove(name) }
            let before = try environment.run(environment.cli, "vm", "info", name)
            let session = try MCPSession(environment: environment, machine: name)
            defer { session.close() }

            _ = try session.call("control_acquire", ["vm": name])
            #expect(try await Accessibility.waitForElement("control.accessory", in: Self.worker) != nil)
            let during = try environment.run(environment.cli, "vm", "info", name)
            _ = try session.call("control_release", ["vm": name])
            let after = try environment.run(environment.cli, "vm", "info", name)

            let size = { (info: String) in info.firstMatch(of: /Display (\d+) x (\d+)/).map { "\($0.1)x\($0.2)" } }
            #expect(size(before) == size(during) && size(during) == size(after))
        }

        // Runs with the command line alone.
        @Test(.timeLimit(.minutes(10))) func anotherSessionWaitsForTheLease() async throws {
            let environment = try #require(environment)
            let name = try machine("safety-lease", in: environment)
            defer { environment.remove(name) }
            let first = try MCPSession(environment: environment, machine: name)
            defer { first.close() }
            let second = try MCPSession(environment: environment, machine: name)
            defer { second.close() }

            #expect(try first.call("vm_exec", ["vm": name, "argv": ["true"]])["isError"] == nil)
            let refused = try second.call("vm_exec", ["vm": name, "argv": ["true"]])
            #expect(text(refused).contains("drives this machine"), "\(text(refused))")

            _ = try first.call("control_release", ["vm": name])
            #expect(try second.call("vm_exec", ["vm": name, "argv": ["true"]])["isError"] == nil)
        }

        // Runs with the command line alone: an agent's clone is its own, with no shares and its clipboard off, and its
        // maker changes it without a question. The clone stays stopped, so one guest runs.
        @Test(.timeLimit(.minutes(10))) func anAgentsCloneIsItsOwn() async throws {
            let environment = try #require(environment)
            let name = try machine("safety-clone", in: environment)
            let clone = "\(name)-copy"
            defer { environment.remove(name) }
            defer { environment.remove(clone) }
            try environment.allowAgentsToMakeMachines()
            let session = try MCPSession(environment: environment, machine: name)
            defer { session.close() }

            let cloned = try session.call("vm_clone", ["source": name, "name": clone])
            #expect(cloned["isError"] == nil, "\(text(cloned))")
            let made = try #require(cloned["structuredContent"] as? [String: Any])
            #expect((made["shares"] as? [Any])?.isEmpty ?? true)
            #expect(made["clipboard"] as? String == "off" && made["creator"] as? String != nil, "\(made)")

            let snapshot = try session.call("vm_snapshot", ["vm": clone, "name": "mine", "wait_seconds": 0])
            #expect(snapshot["isError"] == nil, "\(text(snapshot))")
        }

        // Runs with the command line alone.
        @Test(.timeLimit(.minutes(10))) func endingTheSessionMakesTheNextLeaseAsk() async throws {
            let environment = try #require(environment)
            let name = try machine("safety-end", in: environment)
            defer { environment.remove(name) }
            let session = try MCPSession(environment: environment, machine: name)
            defer { session.close() }
            #expect(try session.call("vm_exec", ["vm": name, "argv": ["true"]])["isError"] == nil)

            let ended = try environment.run(environment.cli, "vm", "control", name, "--end")
            #expect(ended.contains("ended"), "\(ended)")

            let next = try session.call("vm_exec", ["vm": name, "argv": ["true"], "wait_seconds": 0])
            #expect(text(next).contains("asks the person"), "\(text(next))")
        }

        // Runs with the command line alone: View Only takes the place of the yes, and the agent gets a refusal, not a
        // question.
        @Test(.timeLimit(.minutes(10))) func viewOnlyRefusesChanges() async throws {
            let environment = try #require(environment)
            let name = try machine("safety-view", in: environment)
            defer { environment.remove(name) }
            let session = try MCPSession(environment: environment, machine: name)
            defer { session.close() }
            let keys: [String: Any] = ["vm": name, "actions": [["action": "key", "text": "shift"]]]
            #expect(try session.call("input_actions", keys)["isError"] == nil)

            try environment.allowAgents(on: name, viewOnly: true)

            #expect(try session.call("screen_capture", ["vm": name, "max_long_edge": 256])["isError"] == nil)
            let refused = try session.call("input_actions", keys)
            #expect(text(refused).contains("lets you look at this machine"), "\(text(refused))")
            let grant = try environment.auditRecords(of: name).last { $0.type == .call && $0.op == "grant" }
            #expect(grant != nil)
        }
    }
}
