import Foundation

// Errors only an agent's session gets. Their words name MCP's tools, which `osmates agent call <tool>` runs on the
// command line too (ADR-0104 point 2, ADR-0143).
public enum AgentSessionWords {
    static func notPermitted(_ denial: PermissionDenial) -> Explanation {
        let problem =
            switch denial.reason {
            case .profile(let profile):
                "This session's profile, \(profile.rawValue), does not allow \(denial.operation). The profile is the one "
                    + "osmates mcp was set up with."
            case .personOnly:
                "\(denial.operation) is for the person only; ask them to do it in OSMates or with the osmates command."
            case .viewOnly:
                "The person lets you look at this machine and not change it, so \(denial.operation) is refused. Only "
                    + "they change that, in OSMates' Permissions."
            case .unidentifiedClient:
                "OSMates cannot tell which program runs this command, so it opens no agent session for it."
            case .sessionEnded:
                "This agent's session ended when its program exited."
            }
        let suggestion: String? =
            if case .unidentifiedClient = denial.reason {
                "Run it from your agent, or connect the agent over MCP."
            } else { nil }
        return Explanation(problem: problem, suggestion: suggestion)
    }

    static func approvalPending(_ ticket: ApprovalTicket) -> Explanation {
        Explanation(
            problem: "Nothing ran yet. OSMates on this Mac asks the person: \(ticket.summary) The question stays open "
                + "until \(ticket.expiresAt.formatted(.iso8601)).",
            suggestion: "Call again with the same arguments to keep waiting.",
            kind: .temporary)
    }

    static func approvalRefused(_ summary: String, until: Date) -> Explanation {
        Explanation(
            problem: "The person chose Don't Allow: \(summary) OSMates does not ask again before "
                + "\(until.formatted(.iso8601)).",
            suggestion: "Ask the person in your conversation instead.")
    }

    static func controlHeld(by holder: String, until: Date) -> Explanation {
        Explanation(
            problem: "\(holder) drives this machine until \(until.formatted(.iso8601)).",
            suggestion: "Wait with control_acquire and wait_seconds, or ask the person.", kind: .temporary)
    }

    static func controlPausedByPerson(_ machine: String, since: Date, interruptedInput: Bool) -> Explanation {
        guard !interruptedInput else {
            return Explanation(
                problem: "The person took control of “\(machine)” at \(ServiceError.clock(since)); this action stopped "
                    + "part way, and the keys and buttons it held were let go.")
        }
        return Explanation(
            problem: "The person took control of “\(machine)” at \(ServiceError.clock(since)) and paused this session. "
                + "Keys and buttons this session held were let go. Input and changes are refused until they choose "
                + "Resume Agent; reading the screen, files and events still works.",
            suggestion: "Wait for controlResumed with vm_events, then take a screenshot before acting again.",
            kind: .temporary)
    }

    static func controlEnded(_ machine: String, interruptedInput: Bool) -> Explanation {
        Explanation(
            problem: interruptedInput
                ? "This session's lease of “\(machine)” ended while this action ran: it stopped part way, and the "
                    + "keys and buttons it held were let go."
                : "This session's lease of “\(machine)” ended as it started, before this action reached the guest.",
            suggestion: "vm_events says why the lease ended.")
    }

    static func controlRefusedForMicrophone(_ machine: String) -> Explanation {
        Explanation(
            problem:
                "“\(machine)” records from the Mac's microphone in this run, or in the run its saved memory resumes, so "
                + "no agent may drive it.",
            suggestion:
                "Ask the person to turn its microphone off, then restart it, or start it from its disk if it is "
                + "suspended; reading the screen, files and events still works.")
    }

    static func notThisSessionsProcess(_ process: String) -> Explanation {
        Explanation(problem: "Process \(process) was not started by this session.")
    }

    static func notThisSessionsJob(_ job: String) -> Explanation {
        Explanation(problem: "Job \(job) was not started by this session.")
    }
}
