import Foundation
import OSMatesApplication
import OSMatesDomain
import Observation

// This Mac's question, or a paired Mac's with that Mac (ADR-0279).
public struct WaitingQuestion: Identifiable, Hashable, Sendable {
    public struct ID: Hashable, Sendable {
        public var question: ApprovalID
        public var mac: RemoteDeviceID?

        public init(_ question: ApprovalID, mac: RemoteDeviceID? = nil) {
            self.question = question
            self.mac = mac
        }
    }

    public var question: ApprovalRequest
    public var mac: RemoteDeviceID?
    public var macName: String?

    public init(_ question: ApprovalRequest, mac: RemoteDeviceID? = nil, macName: String? = nil) {
        self.question = question
        self.mac = mac
        self.macName = macName
    }

    public var id: ID {
        ID(question.id, mac: mac)
    }
}

@MainActor
@Observable
public final class AgentQuestions {
    // A click or a key meant for what was there before answers nothing.
    public static let unanswerable = Duration.seconds(1)

    public let approvals: ApprovalModel
    public let remoteMacs: RemoteMacsModel
    // The app's panel, in front and with the keyboard.
    @ObservationIgnored public var present: @MainActor () -> Void = {}
    // Why an answer from a notification was not taken, until the next answer.
    public private(set) var failures: [WaitingQuestion.ID: Explanation] = [:]
    private var requested: WaitingQuestion.ID?
    // The whole question as it was read, so one that changed is not answerable either.
    private var read: WaitingQuestion?
    @ObservationIgnored private let clock: any Clock<Duration>

    public init(
        approvals: ApprovalModel, remoteMacs: RemoteMacsModel, clock: any Clock<Duration> = ContinuousClock()
    ) {
        self.approvals = approvals
        self.remoteMacs = remoteMacs
        self.clock = clock
    }

    // This Mac's from the oldest, then each paired Mac's, after the one asked for.
    public var all: [WaitingQuestion] {
        let questions =
            approvals.questions.map { WaitingQuestion($0) }
            + remoteMacs.macs.flatMap { mac in
                (remoteMacs.approvals[mac.id]?.questions ?? []).map {
                    WaitingQuestion($0, mac: mac.id, macName: mac.name)
                }
            }
        guard let requested, let first = questions.first(where: { $0.id == requested }) else { return questions }
        return [first] + questions.filter { $0.id != requested }
    }

    public var current: WaitingQuestion? {
        all.first
    }

    public var waiting: MenuBarContent.Questions? {
        MenuBarContent.Questions(all)
    }

    public var others: Int {
        max(0, all.count - 1)
    }

    // One no longer open changes nothing.
    @discardableResult
    public func bringFirst(_ id: WaitingQuestion.ID) -> Bool {
        guard all.contains(where: { $0.id == id }) else { return false }
        requested = id
        return true
    }

    public func show(_ id: WaitingQuestion.ID) {
        bringFirst(id)
        present()
    }

    // For as long as the question is on screen as it is now.
    public func appeared(_ question: WaitingQuestion) async {
        read = nil
        do {
            try await clock.sleep(for: Self.unanswerable)
        } catch {
            return
        }
        read = question
    }

    public func disappeared() {
        read = nil
    }

    public func isAnswerable(_ question: WaitingQuestion) -> Bool {
        read == question
    }

    public func answer(_ question: WaitingQuestion.ID, with answer: ApprovalAnswer) async throws {
        failures[question] = nil
        if let mac = question.mac {
            guard let model = remoteMacs.approvals[mac] else {
                throw ServiceError.remoteUnavailable(.remote(.noLongerPaired))
            }
            try await model.answer(question.question, with: answer)
        } else {
            try await approvals.answer(question.question, with: answer)
        }
        if requested == question {
            requested = nil
        }
    }

    // From a notification: one whose answer was not taken shows with why.
    public func deny(_ id: WaitingQuestion.ID) async {
        await respond(to: id, with: .deny)
    }

    // Allow gives the length the notification named, the preselected one. Deleting is only allowed in the panel.
    public func allow(_ id: WaitingQuestion.ID) async {
        guard let question = all.first(where: { $0.id == id })?.question, !question.isDeletion,
            let duration = question.durations.first
        else { return show(id) }
        await respond(to: id, with: .allow(duration))
    }

    private func respond(to id: WaitingQuestion.ID, with answer: ApprovalAnswer) async {
        do {
            try await self.answer(id, with: answer)
        } catch {
            failures[id] = Explanation(error)
            show(id)
        }
    }
}

extension ApprovalRequest {
    public var isDeletion: Bool {
        if case .deleteMachine = subject { true } else { false }
    }
}
