import AppKit
import ApplicationServices
import Foundation
import OSMatesApplication
import OSMatesDomain
import Synchronization
import Testing

final class QuestionReplies: Sendable {
    private let latest = Mutex("No MCP call yet")

    func call(_ session: MCPSession, _ tool: String, _ arguments: [String: Any]) throws -> [String: Any] {
        latest.withLock { $0 = "\(tool) pending: \(arguments)" }
        do {
            let reply = try session.call(tool, arguments)
            let data = try JSONSerialization.data(withJSONObject: reply, options: [.prettyPrinted, .sortedKeys])
            latest.withLock { $0 = String(decoding: data, as: UTF8.self) }
            Attachment.record(data, named: "\(tool)-reply.json")
            return reply
        } catch {
            latest.withLock { $0 = "\(tool): \(error)" }
            Attachment.record(snapshot, named: "mcp-error.txt")
            throw error
        }
    }

    var snapshot: String { latest.withLock { $0 } }
}

// The question's panel, pressed through Accessibility.
struct QuestionWindow {
    private static let app = "com.osmates.OSMates"

    let question: ApprovalRequest
    let environment: IntegrationEnvironment
    let replies: QuestionReplies

    private var panel: AXUIElement? {
        Accessibility.application(Self.app)
            .flatMap { Accessibility.element("question.window", in: $0) }
    }

    // Its buttons take a click a second after it shows this question. Accessibility tests run in English.
    func press(_ button: String) async throws -> Bool {
        let pressed = try await environment.eventually(timeout: .seconds(60)) {
            guard let panel, let title = Accessibility.element("question.title", in: panel),
                Accessibility.value(of: title) == question.title(in: .english),
                let detail = Accessibility.element("question.detail", in: panel),
                Accessibility.value(of: detail) == question.detail(in: .english),
                let button = Accessibility.element(button, in: panel), Accessibility.isEnabled(button)
            else { return false }
            return Accessibility.press(button)
        }
        if !pressed {
            Attachment.record(
                Accessibility.application(Self.app).map(Accessibility.dump) ?? "no app",
                named: "question-window.txt")
            environment.recordQuestions(replies: replies)
        }
        return pressed
    }

    func isGone() async throws -> Bool {
        try await environment.eventually(timeout: .seconds(10)) { panel == nil }
    }
}

extension IntegrationEnvironment {
    func recordQuestions(replies: QuestionReplies) {
        do {
            Attachment.record(try run(cli, "agents", "list", "--json"), named: "pending-questions.json")
        } catch {
            Attachment.record(String(describing: error), named: "pending-questions-error.txt")
        }
        Attachment.record(replies.snapshot, named: "question-mcp-reply.txt")
    }

    // The runner's open question of that subject.
    func question(
        replies: QuestionReplies, matching subject: (ApprovalSubject) -> Bool
    ) async throws -> QuestionWindow? {
        var found: ApprovalRequest?
        _ = try await eventually(timeout: .seconds(30)) {
            let listed = try run(cli, "agents", "list", "--json")
            found = try PublishedJSON.decoder().decode(AgentPermissions.self, from: Data(listed.utf8)).questions.first {
                $0.state == .pending && $0.client.executable == Self.runner && subject($0.subject)
            }
            return found != nil
        }
        guard let found else {
            recordQuestions(replies: replies)
            return nil
        }
        return QuestionWindow(question: found, environment: self, replies: replies)
    }
}
