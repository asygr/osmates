import Foundation
import OSMatesMobileApplication
import OSMatesMobileDomain
import Observation

// What agents ask, on every Mac, and whether this device gets notifications of it.
@Observable
public final class QuestionsModel {
    public enum Status: Hashable, Sendable {
        case waiting
        // The person's answer is on its way.
        case sending(QuestionAnswer)
        // The Mac gets it from iCloud and hasn't said anything yet.
        case sent(QuestionAnswer)
        // The question's time is up and the Mac never said whether an answer came.
        case unconfirmed
        // By this device's clock, while the Mac can't say how the question ended.
        case timeUp
        case ended(QuestionClosing)
        // The Mac has it no more, or in other words.
        case gone
    }

    public enum Notifications: Hashable, Sendable {
        case off, on
        // In the system's settings.
        case denied
        case noAccount, restricted, unavailable
        // iCloud refused what the person chose, or didn't answer.
        case notTurnedOn, notTurnedOff
        // Nothing carries a notification to this app.
        case notInThisBuild
    }

    // Why a Mac sends no notifications here though the person wants them.
    public enum MacIssue: Hashable, Sendable {
        case problem(MacProblem)
        // It doesn't know yet that it should.
        case notTold
        case off
    }

    private(set) var state = QuestionDesk.State()
    // Of the answers no way took, until the next try.
    private var failures: [QuestionReference: AnswerFailure] = [:]
    // Under way in this app, apart from those only iCloud has.
    private var sending: Set<QuestionReference> = []
    private var ended: [QuestionReference: AgentQuestion] = [:]
    // One that came while the app was open, until its label is gone.
    public var arrived: AgentQuestion?
    // A Mac's first list has nothing new in it.
    private var known: Set<QuestionReference> = []
    private var knownMacs: Set<String> = []
    public private(set) var macs: [MacSnapshot] = []
    // Moves when a question's time is up.
    public private(set) var now: Date

    private let desk: QuestionDesk
    private let clock: () -> Date
    private var follower: Task<Void, Never>?
    private var timer: Task<Void, Never>?
    @ObservationIgnored var listChanged: () -> Void = {}

    init(desk: QuestionDesk, clock: @escaping () -> Date = { .now }) {
        self.desk = desk
        self.clock = clock
        now = clock()
    }

    func start() {
        guard follower == nil else { return }
        follower = Task { [desk, weak self] in
            for await state in desk.updates { self?.show(state) }
        }
    }

    func stop() async {
        follower?.cancel()
        timer?.cancel()
        await desk.stop()
    }

    private func show(_ state: QuestionDesk.State) {
        self.state = state
        changed()
    }

    func show(_ macs: [MacSnapshot]) {
        self.macs = macs
        changed()
        Task { [desk] in await desk.follow() }
    }

    private func changed() {
        defer { listChanged() }
        now = clock()
        let waiting = all.filter(isOpen)
        let new = waiting.last { !known.contains($0.reference) && knownMacs.contains($0.macID) }
        if let new { arrived = new }
        if let shown = arrived, !waiting.contains(where: { $0.reference == shown.reference }) { arrived = nil }
        known.formUnion(all.map(\.reference))
        knownMacs.formUnion(macs.filter(\.isCurrent).map(\.id))
        timer?.cancel()
        guard let next = waiting.map(\.expiresAt).filter({ $0 > now }).min() else { return }
        timer = Task { [weak self, wait = next.timeIntervalSince(now)] in
            guard (try? await Task.sleep(for: .seconds(max(wait, 0) + 0.1))) != nil else { return }
            self?.changed()
        }
    }

    // MARK: - Lists

    // A connected Mac's own list is all there is. Of another, what it said last and what iCloud has.
    private var all: [AgentQuestion] {
        macs.flatMap { mac -> [AgentQuestion] in
            guard !mac.isCurrent else { return mac.questions }
            var questions = Dictionary(mac.questions.map { ($0.id, $0) }) { first, _ in first }
            for found in state.found where found.macID == mac.id && questions[found.id]?.closing == nil {
                questions[found.id] = found
            }
            return questions.values.sorted { ($0.askedAt, $0.id) < ($1.askedAt, $1.id) }
        }
    }

    // Oldest first: it ends first.
    public var waiting: [AgentQuestion] {
        all.filter { status(of: $0) == .waiting }.sorted { $0.askedAt < $1.askedAt }
    }

    // Answered, over, or on the way to its Mac. Newest first.
    public var earlier: [AgentQuestion] {
        all.filter { status(of: $0) != .waiting }.sorted { $0.askedAt > $1.askedAt }
    }

    // Also one the Mac's list doesn't have, as from a notification.
    public func question(_ reference: QuestionReference) -> AgentQuestion? {
        all.first { $0.reference == reference } ?? ended[reference]
            ?? state.found.first { $0.reference == reference }
    }

    public func status(of question: AgentQuestion) -> Status {
        if let closing = question.closing ?? ended[question.reference]?.closing { return .ended(closing) }
        if case .gone = failures[question.reference] { return .gone }
        if let sent = state.answers[question.reference] {
            if sending.contains(question.reference) { return .sending(sent.answer) }
            return now < question.expiresAt ? .sent(sent.answer) : .unconfirmed
        }
        return isOpen(question) ? .waiting : .timeUp
    }

    // The Mac's clock alone ends a question, so what a connected Mac lists as open is open.
    private func isOpen(_ question: AgentQuestion) -> Bool {
        let mac = macs.first { $0.id == question.macID }
        if mac?.isCurrent == true, let listed = mac?.questions.first(where: { $0.id == question.id }) {
            return listed.closing == nil
        }
        return question.isWaiting(at: now)
    }

    // Nil once it is up by this device's clock, whatever the Mac says.
    public func timeLeft(of question: AgentQuestion) -> ClosedRange<Date>? {
        now < question.expiresAt ? min(question.askedAt, now)...question.expiresAt : nil
    }

    public func macName(of question: AgentQuestion) -> String {
        macs.first { $0.id == question.macID }?.mac.name ?? ""
    }

    // MARK: - Answering

    public func failure(of question: AgentQuestion) -> AnswerFailure? { failures[question.reference] }

    // Whether anything came of it. Why not is in `failure`, or the person cancelled.
    @discardableResult
    public func answer(_ answer: QuestionAnswer, to question: AgentQuestion, reason: String) async -> Bool {
        guard sending.insert(question.reference).inserted else { return false }
        defer { sending.remove(question.reference) }
        failures[question.reference] = nil
        do throws(AnswerFailure) {
            if case .ended(let closed) = try await desk.answer(answer, to: question, reason: reason) {
                ended[question.reference] = closed
            }
            return true
        } catch {
            // The desk's news may come later than this, and until then the answer would look sent.
            show(await desk.state)
            if error != .refused(.keys(.cancelled)) { failures[question.reference] = error }
            return false
        }
    }

    // MARK: - Notifications

    // Nil until this device's settings were read.
    public var notifications: Notifications? {
        guard let cloud = state.cloud, let permission = state.permission else { return nil }
        switch cloud {
        case .notInThisBuild: return .notInThisBuild
        case .noAccount: return .noAccount
        case .restricted: return .restricted
        case .unavailable: return .unavailable
        case .ready: break
        }
        if permission == .denied { return .denied }
        switch state.subscription {
        case .notTurnedOn: return .notTurnedOn
        case .notTurnedOff: return .notTurnedOff
        // iCloud is still being asked.
        case .unknown where state.wantsNotifications: return nil
        case .unknown, .off, .on: return state.wantsNotifications && permission == .allowed ? .on : .off
        }
    }

    public var wantsNotifications: Bool { state.wantsNotifications }

    // The system's question comes once, so only where the person can see why.
    public var canOfferNotifications: Bool { notifications == .off && state.permission == .notAsked }

    // The Macs that send nothing to this device though the person wants it.
    public var notificationIssues: [(mac: PairedMac, issue: MacIssue)] {
        guard notifications == .on, case .ready(let account) = state.cloud else { return [] }
        return macs.compactMap { mac in
            if let answer = state.macs[mac.id] {
                return answer.isOn ? nil : (mac.mac, answer.problem.map { .problem($0) } ?? .off)
            }
            return state.sharedAccounts[mac.id] == account ? nil : (mac.mac, .notTold)
        }
    }

    public func setNotifications(_ isOn: Bool) async {
        if isOn { await desk.turnOnNotifications() } else { await desk.turnOffNotifications() }
    }

    // MARK: - From a notification

    // Nil when nothing in it is a Mac's of this device.
    public func open(token: String) async -> QuestionReference? { await desk.open(token: token)?.reference }

    public func answerFromNotification(token: String, isAllowed: Bool) async {
        await desk.answerFromNotification(token: token, isAllowed: isAllowed)
    }

    public func refresh() async { await desk.refresh() }
}
