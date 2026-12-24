import Foundation
import OSMatesApplication
import OSMatesDomain
import Observation

// The questions one Mac's osmatesd has for the person.
@MainActor
@Observable
public final class ApprovalModel {
    public struct Timing: Sendable {
        public var poll: Duration
        public var retry: Duration
        public var reminder: Duration

        public init(
            poll: Duration = .seconds(25), retry: Duration = .seconds(2), reminder: Duration = .seconds(30)
        ) {
            self.poll = poll
            self.retry = retry
            self.reminder = reminder
        }
    }

    // The notification of a question nobody answered in time.
    public struct Alerts {
        public var remind: @MainActor (ApprovalRequest) -> Void
        public var withdraw: @MainActor (ApprovalID) -> Void

        public init(
            remind: @escaping @MainActor (ApprovalRequest) -> Void = { _ in },
            withdraw: @escaping @MainActor (ApprovalID) -> Void = { _ in }
        ) {
            self.remind = remind
            self.withdraw = withdraw
        }
    }

    // Open questions, oldest first.
    public private(set) var questions: [ApprovalRequest] = []
    public private(set) var failure: (any Error)?
    @ObservationIgnored private var after: UInt64?
    @ObservationIgnored private let access: any AgentAccessService
    @ObservationIgnored private let alerts: Alerts
    @ObservationIgnored private let timing: Timing
    @ObservationIgnored private let clock: any Clock<Duration>
    @ObservationIgnored private var following: Task<Void, Never>?
    @ObservationIgnored private var reminders: [ApprovalID: Task<Void, Never>] = [:]

    public init(
        access: any AgentAccessService, alerts: Alerts = Alerts(), timing: Timing = Timing(),
        clock: any Clock<Duration> = ContinuousClock()
    ) {
        self.access = access
        self.alerts = alerts
        self.timing = timing
        self.clock = clock
    }

    // Once for the app's life, in a task the model owns, also while no window shows (ADR-0111).
    @discardableResult
    public func follow() -> Task<Void, Never> {
        if let following { return following }
        let following = Task { await run() }
        self.following = following
        return following
    }

    public func run() async {
        while !Task.isCancelled {
            do {
                let changed = try await access.approvals(after: after, waiting: timing.poll)
                failure = nil
                take(changed)
            } catch is CancellationError {
                return
            } catch {
                failure = error
                try? await Task.sleep(for: timing.retry)
            }
        }
    }

    func take(_ changed: [ApprovalRequest]) {
        for question in changed {
            after = max(after ?? 0, question.sequence)
            let known = questions.firstIndex { $0.id == question.id }
            switch (question.state, known) {
            case (.pending, nil):
                questions.append(question)
                remind(of: question.id)
            case (.pending, let index?):
                questions[index] = question
            case (_, .some):
                close(question.id)
            case (_, nil):
                break
            }
        }
    }

    public func answer(_ id: ApprovalID, with answer: ApprovalAnswer) async throws {
        try await access.answer(id, with: answer)
        close(id)
    }

    // The Mac that asked is no longer paired.
    func closeAll() {
        for question in questions {
            close(question.id)
        }
    }

    private func remind(of id: ApprovalID) {
        reminders[id] = Task { [clock, timing] in
            do {
                try await clock.sleep(for: timing.reminder)
            } catch {
                return
            }
            guard let question = questions.first(where: { $0.id == id }) else { return }
            alerts.remind(question)
        }
    }

    private func close(_ id: ApprovalID) {
        reminders.removeValue(forKey: id)?.cancel()
        questions.removeAll { $0.id == id }
        alerts.withdraw(id)
    }
}
