import Foundation

// What an explanation is worded from (ADR-0275).
public indirect enum ExplanationCause: Codable, Hashable, Sendable {
    case service(ServiceError)
    case reason(FailureReason)
    // A machine osmatesd left out at login for the Mac's memory (ADR-0123).
    case leftOutForMemory(machine: String, running: UInt64, host: UInt64)
    // Nil when the machine is gone from the list.
    case notRunningAfterLogin(machine: String, VirtualMachineState?, detail: FailureReason?)
    case stillStartingAfterLogin(machine: String, Duration, detail: FailureReason?)
    // The watchdog's (ADR-0158).
    case watchdogLeftStopped(machine: String)
    case watchdogDidNotStart(machine: String, Explanation)
    // A start that ended elsewhere than running and left no failure.
    case notRunning(machine: String, VirtualMachineState, detail: FailureReason?)
    case machineRequest([MachineRequestProblem])
    case openedFile(OpenedFileProblem, file: String)
    // Of the newest image, before it is downloaded (ADR-0221).
    case newestRestoreImage(RestoreImageProblem)
    case loginItemMissing
    case loginItemStillRegistered
    case loginItemNotRegistered(String)
    case creationCut
    case creationInterrupted(CreationInterruption)
    case checkpointFailed(machine: String)
    case updateCancelled(machine: String)
    case failedToStart(detail: FailureReason?)
    case stayedSuspended(detail: FailureReason?)
    // The other Mac closed the connection (ADR-0151).
    case pairingCutShort
    case backgroundService(BackgroundServiceProblem)

    public func explanation(in words: Wording) -> Explanation {
        switch self {
        case .service(let error): error.explanation(in: words)
        case .reason(let reason): Explanation(problem: reason.text(in: words))
        case .leftOutForMemory(let machine, let running, let host):
            words.explanation(
                problem: """
                    Starting \(machine) at login would leave the Mac less than \
                    \(words.binarySize(HostCapacity.memoryKeptForTheMac)) of memory: running machines take \
                    \(words.binarySize(running)) of its \(words.binarySize(host)).
                    """,
                suggestion: "Start it once another machine is shut down or suspended, or give it less memory.",
                actions: [Self.start(machine)], kind: .temporary)
        case .notRunningAfterLogin(let machine, let state, let detail):
            words.explanation(
                problem: Self.afterLogin(machine, state, detail: detail.map { words.clause($0) }),
                actions: [Self.start(machine)])
        case .stillStartingAfterLogin(let machine, let wait, let detail):
            words.explanation(
                problem: detail.map {
                    "\(machine) is still starting \(words.duration(wait)) after the login started it: \(words.clause($0))."
                } ?? "\(machine) is still starting \(words.duration(wait)) after the login started it.",
                suggestion: "It goes on starting; this notice goes once it runs.", kind: .temporary)
        case .watchdogLeftStopped(let machine):
            words.explanation(
                problem: """
                    \(machine)'s guest agent didn't answer for 3 minutes a fourth time within an hour. OSMates restarted \
                    it 3 times, then shut it down and left it stopped.
                    """,
                suggestion: "Start it once you know why its guest agent stops answering; its events say when it did.",
                actions: [Self.start(machine)])
        case .watchdogDidNotStart(let machine, let failure):
            Self.watchdogDidNotStart(machine, failure.explanation(in: words), in: words)
        case .notRunning(let machine, let state, let detail):
            Self.notRunning(machine, state, detail: detail.map { words.clause($0) }, in: words)
        case .machineRequest(let problems):
            Explanation(problem: HostText(host: problems.map { $0.description(in: words) }.joined(separator: " ")))
        case .openedFile(let problem, let file): problem.explanation(file: file, in: words)
        case .newestRestoreImage(let problem): Self.newestRestoreImage(problem, in: words)
        case .loginItemMissing:
            words.explanation(
                problem: "This copy of OSMates lacks its login item.", suggestion: "Download OSMates again.")
        case .loginItemStillRegistered:
            words.explanation(
                problem: "macOS still had OSMates' earlier login item.", suggestion: "Register it again in a moment.")
        case .loginItemNotRegistered(let reason):
            words.explanation(problem: "macOS didn't register OSMates' login item: \(reason)")
        case .creationCut:
            words.explanation(problem: "osmatesd stopped while it worked on it.")
        case .creationInterrupted(let interruption):
            Explanation(problem: interruption.text(in: words))
        case .checkpointFailed(let machine):
            words.explanation(problem: "\(machine)'s checkpoint failed.")
        case .updateCancelled(let machine):
            words.explanation(problem: "The update of \(machine) was cancelled.")
        case .failedToStart(let detail):
            detail.map { Explanation(problem: $0.text(in: words)) }
                ?? words.explanation(problem: "The machine failed to start.")
        case .stayedSuspended(let detail):
            detail.map { Explanation(problem: $0.text(in: words)) }
                ?? words.explanation(problem: "The machine stayed suspended.")
        case .pairingCutShort:
            words.explanation(problem: "The other Mac closed the connection before the pairing was kept.")
        case .backgroundService(let problem):
            problem.explanation(in: words)
        }
    }

    // Nothing to resume yet.
    private static func newestRestoreImage(_ problem: RestoreImageProblem, in words: Wording) -> Explanation {
        var explanation = problem.explanation(file: "", creation: "", in: words)
        explanation.actions = []
        return explanation
    }

    // With the start's own suggestion and actions, or Start when it has none.
    private static func watchdogDidNotStart(
        _ machine: String, _ failure: Explanation, in words: Wording
    ) -> Explanation {
        Explanation(
            code: failure.code,
            problem: words.text(
                """
                \(machine)'s guest agent didn't answer for 3 minutes, so OSMates shut it down to restart it, and it \
                didn't start: \(failure.problem.quoted)
                """),
            suggestion: failure.suggestion, actions: failure.actions.isEmpty ? [start(machine)] : failure.actions,
            kind: failure.kind)
    }

    private static func notRunning(
        _ machine: String, _ state: VirtualMachineState, detail: String?, in words: Wording
    ) -> Explanation {
        let problem: String.LocalizationValue =
            switch (state, detail) {
            case (.failed, let detail?): "\(machine) failed: \(detail)."
            case (.failed, nil): "\(machine) failed."
            case (.stopped, let detail?): "\(machine) stopped: \(detail)."
            case (.stopped, nil): "\(machine) stopped."
            case (.suspended, let detail?): "\(machine) is suspended: \(detail)."
            case (.suspended, nil): "\(machine) is suspended."
            case (.starting, let detail?): "\(machine) is starting: \(detail)."
            case (.starting, nil): "\(machine) is starting."
            case (_, let detail?): "\(machine) isn't running: \(detail)."
            case (_, nil): "\(machine) isn't running."
            }
        return words.explanation(problem: problem, kind: state == .starting ? .temporary : .failed)
    }

    private static func afterLogin(
        _ machine: String, _ state: VirtualMachineState?, detail: String?
    ) -> String.LocalizationValue {
        switch (state, detail) {
        case (.failed?, let detail?): "\(machine) failed after two starts at login: \(detail)."
        case (.failed?, nil): "\(machine) failed after two starts at login."
        case (.stopped?, let detail?): "\(machine) is stopped after two starts at login: \(detail)."
        case (.stopped?, nil): "\(machine) is stopped after two starts at login."
        case (.suspended?, let detail?): "\(machine) is suspended after two starts at login: \(detail)."
        case (.suspended?, nil): "\(machine) is suspended after two starts at login."
        case (.offline?, let detail?): "\(machine) is offline after two starts at login: \(detail)."
        case (.offline?, nil): "\(machine) is offline after two starts at login."
        case (.stopping?, _): "\(machine) is stopping after two starts at login."
        case (.starting?, _), (.running?, _), (.paused?, _):
            "\(machine) isn't running after two starts at login."
        case (nil, _): "\(machine) is gone from the list after two starts at login."
        }
    }

    private static func start(_ machine: String) -> RecoveryAction {
        .start(machine: machine, withoutNetwork: false, queue: false)
    }
}
