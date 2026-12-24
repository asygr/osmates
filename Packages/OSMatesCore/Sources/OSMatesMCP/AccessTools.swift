import Foundation
import OSMatesApplication
import OSMatesDomain

// Nothing here answers a question: only OSMates does (ADR-0282).
extension VirtualMachineToolbox {
    static let approvalPoll = Duration.seconds(5)

    // How long a call waits for the person, below what its client lets it run. The name only sets this.
    static func approvalWait(for client: String?) -> Duration {
        let name = client?.lowercased() ?? ""
        let known: [(String, Duration)] = [
            ("claude-code", .seconds(600)), ("visual studio code", .seconds(600)), ("opencode", .seconds(600)),
            ("gemini-cli", .seconds(540)), ("codex", .seconds(240)), ("claude-ai", .seconds(200)),
        ]
        return known.first { name.hasPrefix($0.0) }?.1 ?? .seconds(45)
    }

    // Waits for the answer to each question the call meets, then runs it again. Nil once it is answered, else what
    // the call returns: nothing ran.
    func wait(
        for ticket: ApprovalTicket, _ context: MCPCallContext, waited polls: inout Int
    ) async -> MCPToolOutcome? {
        let pending = MCPToolOutcome.result(.failure(ServiceError.approvalPending(ticket).explanation))
        guard let access else { return pending }
        let limit = Self.approvalWait(for: context.clientName)
        while Self.approvalPoll * polls < limit {
            polls += 1
            // Far below a job's own progress, which must grow from here.
            await (context.waiting ?? context.progress)?(
                Double(polls) / 1000, nil, "Waiting for you to allow this in OSMates on “\(macName)”")
            do {
                let isLast = Self.approvalPoll * polls >= limit
                let isOver = try await access.waitForApproval(
                    ticket.id, waiting: Self.approvalPoll, keepingOpen: isLast)
                try Task.checkCancellation()
                if isOver { return nil }
            } catch ServiceError.otherBuild(let identity) {
                return await otherBuild(identity)
            } catch {
                return .result(.failure(Self.explanation(of: error)))
            }
        }
        return pending
    }

    func acquireControl(_ arguments: [String: JSONValue]) async throws -> MCPToolResult {
        let name = try Self.string(arguments, "vm")
        let minutes = arguments["minutes"]?.intValue
        if let minutes, !MachineLease.minutes.contains(minutes) {
            throw ToolError("minutes must be between 1 and 240.")
        }
        let wait = arguments["wait_seconds"]?.intValue ?? 0
        guard (0...Self.maximumWait).contains(wait) else {
            throw ToolError("wait_seconds is at most \(Self.maximumWait).")
        }
        let lease = try await service.acquireControl(of: name, minutes: minutes, waiting: .seconds(wait))
        return MCPToolResult(
            content: [
                .text(
                    "This session drives \(name) until \(lease.expiresAt.formatted(.iso8601)); each call of yours "
                        + "renews it, and control_release gives it back. The person can pause you from the machine's "
                        + "window, and closing the Mac's lid or a low battery still puts the Mac to sleep.")
            ],
            structuredContent: try JSONValue(encoding: lease))
    }

    func releaseControl(_ arguments: [String: JSONValue]) async throws -> MCPToolResult {
        let name = try Self.string(arguments, "vm")
        try await service.releaseControl(of: name)
        return MCPToolResult(
            content: [.text("This session no longer drives \(name).")], structuredContent: ["vm": .string(name)])
    }

    // What this client may do with each machine, for vm_list.
    func accessLines(for machines: [VirtualMachineStatus]) async -> [VirtualMachineID: String] {
        guard let access, let granted = try? await access.machineAccess() else { return [:] }
        var lines: [VirtualMachineID: String] = [:]
        for machine in machines {
            let access = granted[machine.id] ?? .asks
            lines[machine.id] = access.spoken + (machine.control.map { "; \($0.summary)" } ?? "")
        }
        return lines
    }
}

extension MachineAccess {
    // For the agent.
    var spoken: String {
        switch self {
        case .asks: "your first use asks the person on the Mac"
        case .use: "you may use it"
        case .viewOnly: "you may look at it and change nothing"
        }
    }
}
