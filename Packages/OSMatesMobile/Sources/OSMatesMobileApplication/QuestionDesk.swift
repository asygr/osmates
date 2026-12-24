import Foundation
import OSMatesMobileDomain

// Questions that didn't come over a Mac's connection, and every answer until the Mac says how the question ended.
public actor QuestionDesk {
    public struct State: Hashable, Sendable {
        // From iCloud or a notification. A Mac that is connected knows better.
        public var found: [AgentQuestion] = []
        // On their way: the Mac hasn't said yet that it took them.
        public var answers: [QuestionReference: SentAnswer] = [:]
        public var wantsNotifications = false
        // Nil until it was asked.
        public var cloud: CloudState?
        public var subscription = CloudSubscription.unknown
        public var permission: NotificationPermission?
        // What each Mac said about pushing questions here.
        public var macs: [String: MacNotifications] = [:]
        // The iCloud account each Mac said it shares with this device. It outlives a restart.
        public var sharedAccounts: [String: String] = [:]

        public init() {}
    }

    public enum Outcome: Hashable, Sendable {
        // The Mac says how the question ended, by this answer or by an earlier one.
        case ended(AgentQuestion)
        // It is in iCloud, or on its way there.
        case waiting
    }

    // What a Mac is told about notifications.
    private struct Wish: Equatable {
        var isOn: Bool
        var account: String?

        // Nil while nobody knows, so that a moment without iCloud turns nothing off.
        init?(_ state: State) {
            guard state.wantsNotifications else {
                self.isOn = false
                return
            }
            switch state.cloud {
            case .ready(let account): (isOn, self.account) = (true, account)
            case .noAccount, .restricted, .notInThisBuild: isOn = false
            case .unavailable, nil: return nil
            }
        }
    }

    private struct Told: Equatable {
        // A Mac that is paired again starts from nothing.
        var deviceID: String
        var connection: Int
        var wish: Wish
    }

    // How long the Mac has to answer before iCloud gets the answer too.
    static let directLimit = Duration.seconds(5)
    // Of a notification's button in all. The system gives an app in the background about 30 seconds.
    static let notificationLimit = Duration.seconds(25)
    static let firstRetry = Duration.seconds(30)
    static let longestRetry = Duration.seconds(960)

    // The newest only: a reader that is late misses nothing it still needs.
    public nonisolated let updates: AsyncStream<State>
    private let update: AsyncStream<State>.Continuation

    public nonisolated let library: MacLibrary
    private let signer: any AnswerSigning
    private let cloud: any QuestionCloud
    private let store: any QuestionStore
    private let notices: any QuestionNotices
    private let clock: any Clock<Duration>
    private let now: @Sendable () -> Date

    public private(set) var state = State()
    // Answers no way took. The same answer again is the same token, in case one arrived after all.
    private var unsent: [QuestionReference: SentAnswer] = [:]
    private var start: Task<Void, Never>?
    // Those `answer` is still busy with.
    private var delivering: Set<QuestionReference> = []
    private var told: [String: Told] = [:]
    // The connection each answer went over again.
    private var resent: [String: Int] = [:]
    // The Macs whose news is worked through, and those with newer news meanwhile.
    private var following: Set<String> = []
    private var changed: Set<String> = []
    // What the person chose last. The state has it once iCloud did its part.
    private var wantsSubscription = false
    private var subscribedAccounts: Set<String> = []
    private var subscribing: Task<Void, Never>?
    private var retry: Task<Void, Never>?
    private var retryDelay = QuestionDesk.firstRetry

    public init(
        library: MacLibrary, signer: any AnswerSigning, cloud: any QuestionCloud, store: any QuestionStore,
        notices: any QuestionNotices, clock: any Clock<Duration> = ContinuousClock(),
        now: @escaping @Sendable () -> Date = { .now }
    ) {
        self.library = library
        self.signer = signer
        self.cloud = cloud
        self.store = store
        self.notices = notices
        self.clock = clock
        self.now = now
        (updates, update) = AsyncStream.makeStream(of: State.self, bufferingPolicy: .bufferingNewest(1))
    }

    // Everything waits for what was kept, so that nothing is written over it.
    private func started() async {
        if start == nil {
            start = Task {
                let kept = (try? await store.load()) ?? KeptQuestions()
                state.wantsNotifications = kept.wantsNotifications
                state.sharedAccounts = kept.sharedAccounts
                wantsSubscription = kept.wantsNotifications
                subscribedAccounts = kept.subscribedAccounts
                for answer in kept.answers where now() < answer.expiresAt { state.answers[answer.question] = answer }
                show()
            }
        }
        await start?.value
    }

    public func stop() {
        retry?.cancel()
        update.finish()
    }

    // On every return to the app, and when a notification comes while it is open.
    public func refresh() async {
        await started()
        retryDelay = Self.firstRetry
        await readAgain()
    }

    private func readAgain() async {
        retry?.cancel()
        state.permission = await notices.permission()
        state.cloud = await cloud.state()
        show()
        // A Mac that couldn't push may be able to now.
        for (id, answer) in state.macs where !answer.isOn && state.wantsNotifications { told[id] = nil }
        async let following: Void = follow()
        await readCloud()
        await matchSubscription()
        await following
        retryLater()
    }

    private func readCloud() async {
        guard case .ready = state.cloud, let found = try? await cloud.questions(of: library.known()) else { return }
        // One from a notification may not be in the zone's changes yet.
        let known = Set(found.map(\.reference))
        state.found = found + state.found.filter { !known.contains($0.reference) && $0.isWaiting(at: now()) }
        show()
        await notices.clearNews()
    }

    // Nil when the words in the notification aren't a Mac's of this device.
    public func open(token: String) async -> AgentQuestion? {
        await started()
        guard let question = signer.question(token: token, of: await library.known()) else { return nil }
        if !state.found.contains(where: { $0.reference == question.reference }) {
            state.found.append(question)
            show()
        }
        return question
    }

    // MARK: - Answering

    // `reason` stands beside Touch ID or the passcode when the answer needs the person.
    public func answer(
        _ answer: QuestionAnswer, to question: AgentQuestion, reason: String = ""
    ) async throws(AnswerFailure) -> Outcome {
        await started()
        guard let mac = await library.known().first(where: { $0.id == question.macID }) else {
            throw .refused(.removed)
        }
        let sent = try await signed(answer, to: question, of: mac, reason: reason)
        delivering.insert(question.reference)
        defer { delivering.remove(question.reference) }
        state.answers[question.reference] = sent
        show()
        await keep()
        do throws(AnswerFailure) {
            let outcome = try await deliver(sent)
            if case .ended(let ended) = outcome { await took(ended) }
            return outcome
        } catch {
            state.answers[question.reference] = nil
            if case .notSent = error { unsent[question.reference] = sent }
            show()
            await keep()
            throw error
        }
    }

    // From a notification, where no page can say that it failed.
    public func answerFromNotification(token: String, isAllowed: Bool) async {
        let question = await open(token: token)
        let name = await library.known().first { $0.id == question?.macID }?.name ?? ""
        guard let failure = await failure(answering: question, isAllowed: isAllowed) else { return }
        await notices.say(failure, about: question, macName: name)
    }

    // Nil when the answer is with the Mac or in iCloud.
    private func failure(answering question: AgentQuestion?, isAllowed: Bool) async -> LostAnswer? {
        // A notification has no other Allow, and nobody was asked for a proof.
        guard let question, let answer = isAllowed ? question.quickAllow.map(QuestionAnswer.allow) : .deny
        else { return .failed }
        let failure: LostAnswer?? = await within(Self.notificationLimit, on: clock) {
            do throws(AnswerFailure) {
                _ = try await self.answer(answer, to: question)
                return nil
            } catch {
                switch error {
                case .notSent: return .notSent
                case .gone: return .gone
                case .refused(.keys), .refused(.cannotConfirm): return .failed
                case .refused: return .refused
                }
            }
        }
        return failure ?? .notSent
    }

    private func signed(
        _ answer: QuestionAnswer, to question: AgentQuestion, of mac: PairedMac, reason: String
    ) async throws(AnswerFailure) -> SentAnswer {
        if let earlier = unsent.removeValue(forKey: question.reference), earlier.answer == answer { return earlier }
        do {
            return try await Confirming.$reason.withValue(reason) {
                try await signer.sign(
                    answer, to: question, of: mac, isConfirmed: question.needsConfirmation(answer))
            }
        } catch {
            throw .refused(error as? MacFailure ?? .unreachable)
        }
    }

    private func deliver(_ answer: SentAnswer) async throws(AnswerFailure) -> Outcome {
        let failure: MacFailure
        do throws(MacFailure) {
            return .ended(try await direct(answer))
        } catch {
            failure = error
        }
        if Self.isGone(failure) { throw .gone }
        switch failure {
        case .refused, .cannotConfirm, .removed, .appTooOld, .macTooOld, .keys: throw .refused(failure)
        default: break
        }
        guard await readsCloud(answer.question) else { throw .notSent(failure) }
        // The same bytes by the other way. The Mac takes whichever comes first.
        do { try await cloud.send(answer) } catch { throw .notSent(failure) }
        return .waiting
    }

    // Only a Mac that shares this iCloud finds an answer there. A question that came that way proves it.
    private func readsCloud(_ question: QuestionReference) async -> Bool {
        if state.found.contains(where: { $0.reference == question }) { return true }
        guard let shared = state.sharedAccounts[question.macID] else { return false }
        if state.cloud == nil { state.cloud = await cloud.state() }
        return state.cloud == .ready(account: shared)
    }

    private static func isGone(_ failure: MacFailure) -> Bool {
        failure.isRefusal(MacProblem.noSuchQuestion) || failure.isRefusal(MacProblem.questionChanged)
    }

    private func direct(_ answer: SentAnswer) async throws(MacFailure) -> AgentQuestion {
        try await library.visit(answer.question.macID, within: Self.directLimit) { link throws(MacFailure) in
            try await link.send(answer)
        }
    }

    private func took(_ question: AgentQuestion) async {
        state.answers[question.reference] = nil
        if let index = state.found.firstIndex(where: { $0.reference == question.reference }) {
            state.found[index] = question
        }
        show()
        await library.took(question)
        await keep()
    }

    // MARK: - What the Macs say

    // With every change of the library. One Mac that is slow holds up no other.
    public func follow() async {
        await started()
        guard let known = await library.macIDs else { return }
        forget(allBut: known)
        await withTaskGroup { group in
            for mac in await library.current { group.addTask { await self.follow(mac.id) } }
        }
    }

    private func forget(allBut known: Set<String>) {
        let kept = state
        state.found.removeAll { !known.contains($0.macID) }
        state.answers = state.answers.filter { known.contains($0.key.macID) }
        state.macs = state.macs.filter { known.contains($0.key) }
        state.sharedAccounts = state.sharedAccounts.filter { known.contains($0.key) }
        if state != kept { show() }
    }

    // One at a time for a Mac, and each step reads what the Mac has by then.
    private func follow(_ macID: String) async {
        guard following.insert(macID).inserted else {
            changed.insert(macID)
            return
        }
        defer { following.remove(macID) }
        repeat {
            changed.remove(macID)
            await settle(macID)
            if let mac = await library.current(macID) { await notices.clear(mac.questions, of: macID) }
            await tell(macID)
        } while changed.contains(macID)
    }

    // An answer whose question the Mac closed has done its work. Any other goes there again.
    private func settle(_ macID: String) async {
        for reference in state.answers.keys where reference.macID == macID {
            guard let mac = await library.current(macID) else { return }
            guard let answer = state.answers[reference], !delivering.contains(reference) else { continue }
            if mac.questions.contains(where: { $0.id == reference.questionID && $0.closing != nil }) {
                await drop(answer)
                continue
            }
            guard resent[answer.id] != mac.connection else { continue }
            resent[answer.id] = mac.connection
            do throws(MacFailure) {
                await took(try await direct(answer))
            } catch {
                // The Mac would refuse the one in iCloud too, unless it only has no time or no room now.
                if case .refused(let problem) = error, !problem.isTemporary { await drop(answer) }
            }
        }
    }

    private func drop(_ answer: SentAnswer) async {
        guard state.answers[answer.question] == answer else { return }
        state.answers[answer.question] = nil
        state.found.removeAll { $0.reference == answer.question }
        show()
        await keep()
    }

    // MARK: - Notifications

    // Asks for the permission, and gives what came of it.
    public func turnOnNotifications() async {
        await started()
        guard await notices.ask() else {
            state.permission = await notices.permission()
            return show()
        }
        state.permission = .allowed
        await choose(true)
    }

    public func turnOffNotifications() async {
        await started()
        state.wantsNotifications = false
        await choose(false)
    }

    private func choose(_ isWanted: Bool) async {
        wantsSubscription = isWanted
        state.cloud = await cloud.state()
        await matchSubscription()
        await follow()
    }

    // Makes iCloud do what the person chose, one try after the other.
    private func matchSubscription() async {
        let task = Task { [last = subscribing] in
            await last?.value
            await matchOnce()
        }
        subscribing = task
        await task.value
    }

    private func matchOnce() async {
        let isWanted = wantsSubscription
        if case .ready(let account) = state.cloud {
            if isWanted {
                await subscribe(account)
            } else if subscribedAccounts.contains(account) {
                await unsubscribe(account)
            } else {
                state.subscription = .off
            }
        } else {
            state.subscription = .unknown
        }
        // Unless the person chose again meanwhile, which the next try is about. What couldn't be turned on isn't on, and
        // what was on before is tried again.
        if wantsSubscription == isWanted {
            if !isWanted || state.subscription.isOn { state.wantsNotifications = isWanted }
            wantsSubscription = state.wantsNotifications
        }
        show()
        await keep()
    }

    // Once for each run of the app: another device of the person can have ended it.
    private func subscribe(_ account: String) async {
        guard state.subscription != .on(account: account) else { return }
        // Kept first: a try nobody heard the end of may have worked.
        subscribedAccounts.insert(account)
        await keep()
        do {
            try await cloud.subscribe()
            state.subscription = .on(account: account)
        } catch {
            state.subscription = .notTurnedOn
        }
    }

    private func unsubscribe(_ account: String) async {
        do {
            try await cloud.unsubscribe()
            subscribedAccounts.remove(account)
            state.subscription = .off
        } catch {
            state.subscription = .notTurnedOff
        }
    }

    private func retryLater() {
        let isOpen =
            state.wantsNotifications && (state.cloud == .unavailable || state.subscription == .notTurnedOn)
            || state.subscription == .notTurnedOff
        guard isOpen else { return }
        retry?.cancel()
        retry = Task { [clock, delay = retryDelay, weak self] in
            guard (try? await clock.sleep(for: delay)) != nil else { return }
            await self?.retryNow()
        }
        retryDelay = min(retryDelay * 2, Self.longestRetry)
    }

    private func retryNow() async {
        // Its own task goes on, so that reading again doesn't cancel it.
        retry = nil
        await readAgain()
    }

    // Once for a connection and what there is to say: the Mac may have been told by an older app.
    private func tell(_ macID: String) async {
        if state.cloud == nil { state.cloud = await cloud.state() }
        guard let mac = await library.current(macID), let wish = Wish(state) else { return }
        let new = Told(deviceID: mac.mac.deviceID, connection: mac.connection, wish: wish)
        guard told[macID] != new else { return }
        told[macID] = new
        do throws(MacFailure) {
            let answer = try await library.read(macID) { link throws(MacFailure) in
                try await link.setNotifications(wish.isOn, account: wish.account)
            }
            state.macs[macID] = answer
            state.sharedAccounts[macID] = answer.isOn ? wish.account : nil
            show()
            await keep()
        } catch {
            // Next time, unless this Mac has no notifications at all.
            if !error.isRefusal(MacProblem.noSuchOperation) { told[macID] = nil }
        }
    }

    // MARK: -

    private func keep() async {
        try? await store.save(
            KeptQuestions(
                answers: state.answers.values.sorted { $0.id < $1.id }, wantsNotifications: state.wantsNotifications,
                sharedAccounts: state.sharedAccounts, subscribedAccounts: subscribedAccounts))
    }

    private func show() { update.yield(state) }
}
