import Foundation
import OSMatesMobileApplication
import OSMatesMobileDomain
import OSMatesMobileQuestions
import OSMatesRemoteProtocol
import Synchronization

extension AgentQuestion {
    // Asked now for 10 minutes. A use of a machine with a session as its quick Allow.
    public static func sample(
        _ id: String = "q1", mac: String = "studio", askedAt: Date = .now, lasting: TimeInterval = 600
    ) -> AgentQuestion {
        AgentQuestion(
            id: id, macID: mac, title: "Allow “Codex” to use “Debian”?", summary: "Use “Debian”",
            asker: Asker(name: "Codex", identity: .signed(by: "OpenAI")), machineID: "m1", machineName: "Debian",
            subject: .useMachine(
                Access(
                    needed: [QuestionOffer("observe", "See the screen")],
                    offered: [QuestionOffer("exec_admin", "Run commands as an administrator")])),
            durations: [QuestionOffer("session", "For This Session"), QuestionOffer("always", "Always")],
            quickAllow: .session, askedAt: askedAt, expiresAt: askedAt + lasting, token: "token-\(id)")
    }

    public func closed(
        _ reason: QuestionClosing.Reason, by closer: QuestionClosing.Closer, decision: QuestionAnswer? = nil
    ) -> AgentQuestion {
        var question = self
        question.closing = QuestionClosing(reason, at: .now, by: closer, decision: decision)
        return question
    }
}

extension QuestionAnswer {
    public static let session = QuestionAnswer(isAllowed: true, scopes: ["observe"], duration: "session")
}

// Numbers its answers, so that a test sees which one was sent again.
public final class FakeSigner: AnswerSigning {
    private let state = Mutex<(count: Int, failure: MacFailure?, known: [AgentQuestion], reasons: [String])>(
        (0, nil, [], []))

    public init(known: [AgentQuestion] = []) { state.withLock { $0.known = known } }

    public func fail(_ failure: MacFailure?) { state.withLock { $0.failure = failure } }
    public var reasons: [String] { state.withLock { $0.reasons } }

    public func question(token: String, of macs: [PairedMac]) -> AgentQuestion? {
        state.withLock { $0.known }.first { question in
            question.token == token && macs.contains { $0.id == question.macID }
        }
    }

    public func sign(
        _ answer: QuestionAnswer, to question: AgentQuestion, of mac: PairedMac, isConfirmed: Bool
    ) async throws(MacFailure) -> SentAnswer {
        let (count, failure) = state.withLock { state in
            state.count += 1
            state.reasons.append(Confirming.reason)
            return (state.count, state.failure)
        }
        if let failure { throw failure }
        return SentAnswer(
            id: "a\(count)", question: question.reference, answer: answer, isConfirmed: isConfirmed,
            sealed: "sealed-\(count)", expiresAt: question.expiresAt)
    }
}

public actor FakeCloud: QuestionCloud {
    public var current: CloudState
    public private(set) var sent: [SentAnswer] = []
    public private(set) var isSubscribed = false
    public private(set) var subscribeCount = 0
    private var found: [AgentQuestion]
    private var isBroken = false
    private var refusesSubscriptions = false
    private var never: AsyncStream<Void>?

    public init(_ state: CloudState = .notInThisBuild, questions: [AgentQuestion] = []) {
        current = state
        found = questions
    }

    public func set(questions: [AgentQuestion]) { found = questions }
    public func breakDown() { isBroken = true }
    public func set(_ state: CloudState) { current = state }
    public func refuseSubscriptions(_ isRefused: Bool = true) { refusesSubscriptions = isRefused }
    // The next answers get no reply.
    public func hang() { never = AsyncStream { _ in } }

    private func check() throws {
        guard case .ready = current, !isBroken else { throw CloudFailure.notInThisBuild }
    }

    public func state() -> CloudState { current }
    public func subscribe() throws {
        subscribeCount += 1
        try check()
        if refusesSubscriptions { throw CloudFailure.nameTaken }
        isSubscribed = true
    }
    public func unsubscribe() throws {
        try check()
        if refusesSubscriptions { throw CloudFailure.nameTaken }
        isSubscribed = false
    }
    public func questions(of macs: [PairedMac]) throws -> [AgentQuestion] {
        try check()
        return found
    }
    public func send(_ answer: SentAnswer) async throws {
        try check()
        if let never {
            for await _ in never {}
            throw CancellationError()
        }
        sent.append(answer)
    }
}

public actor MemoryQuestionStore: QuestionStore {
    public private(set) var kept: KeptQuestions

    public init(_ kept: KeptQuestions = KeptQuestions()) { self.kept = kept }

    public func load() -> KeptQuestions { kept }
    public func save(_ kept: KeptQuestions) { self.kept = kept }
}

public actor FakeNotices: QuestionNotices {
    private var answer: NotificationPermission
    private var current: NotificationPermission
    // The questions that still waited when a Mac's notifications were cleared last.
    public private(set) var waiting: [String: Set<String>] = [:]
    public private(set) var lost: [LostAnswer] = []
    public private(set) var newsWasCleared = false

    // `answer` is what the person says when the system asks.
    public init(_ permission: NotificationPermission = .notAsked, answer: NotificationPermission = .allowed) {
        current = permission
        self.answer = answer
    }

    public func permission() -> NotificationPermission { current }
    public func ask() -> Bool {
        if current == .notAsked { current = answer }
        return current == .allowed
    }
    public func clear(_ questions: [AgentQuestion], of macID: String) {
        waiting[macID] = Set(questions.filter { $0.closing == nil }.map(\.id))
    }
    public func clearNews() { newsWasCleared = true }
    public func say(_ failure: LostAnswer, about question: AgentQuestion?, macName: String) { lost.append(failure) }
}

// iCloud's zone in memory.
public actor FakeRecords: QuestionRecords {
    public struct NoReply: Error {}

    public private(set) var records: [String: QuestionRecord] = [:]
    public private(set) var isSubscribed = false
    private var name: Result<String, CloudFailure>
    private var losesNextReply = false

    public init(userName: Result<String, CloudFailure> = .success("_user")) { name = userName }

    public func put(_ record: QuestionRecord) { records[record.name] = record }
    // The next record arrives and nobody hears of it.
    public func loseNextReply() { losesNextReply = true }

    public func userName() throws -> String { try name.get() }
    public func create(_ record: QuestionRecord) throws -> Bool {
        guard records[record.name] == nil else { return false }
        records[record.name] = record
        guard !losesNextReply else {
            losesNextReply = false
            throw NoReply()
        }
        return true
    }
    public func record(named name: String) -> QuestionRecord? { records[name] }
    public func all() -> [QuestionRecord] { Array(records.values) }
    public func subscribe() { isSubscribed = true }
    public func unsubscribe() { isSubscribed = false }
}

extension QuestionDesk {
    // For a test about something else.
    public init(_ library: MacLibrary) {
        self.init(
            library: library, signer: FakeSigner(), cloud: FakeCloud(), store: MemoryQuestionStore(),
            notices: FakeNotices())
    }
}
