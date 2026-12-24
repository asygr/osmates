import Foundation
import OSMatesMobileDomain
import OSMatesMobileTesting
import Testing

@testable import OSMatesMobileApplication

@Suite(.timeLimit(.minutes(1))) struct OrderTests {
    let connector = ScriptedConnector()
    let clock = ManualClock()
    let keeper: MacKeeper
    let shown: AsyncStream<MacSnapshot>
    let show: AsyncStream<MacSnapshot>.Continuation

    init() {
        let (shown, show) = AsyncStream.makeStream(of: MacSnapshot.self)
        self.shown = shown
        self.show = show
        keeper = MacKeeper(
            mac: .sample(), connector: connector, clock: clock, now: { .distantPast },
            changed: { show.yield($0) })
    }

    func next(_ isIt: (MacSnapshot) -> Bool) async throws -> MacSnapshot {
        for await snapshot in shown where isIt(snapshot) { return snapshot }
        throw CancellationError()
    }

    func connected(_ link: FakeLink) async throws {
        connector.answer(link)
        await keeper.connect()
        link.send(.caughtUp, id: "r1-0")
        _ = try await next(\.isCurrent)
    }

    let stop = MacOrder.machine("m1", .shutDown)
    func job(_ state: MacJob.State = .running, at time: TimeInterval = 0) -> MacJob {
        MacJob(id: "j1", kind: .shutDown, state: state, machineID: "m1", updatedAt: Date(timeIntervalSince1970: time))
    }

    // MARK: - Orders

    @Test func aStartedJobIsShownBeforeItsEvent() async throws {
        let link = FakeLink()
        try await connected(link)
        link.answer(.success(.job(job())))
        #expect(try await keeper.carryOut(stop, key: OrderKey()) == .job(job()))
        #expect(await keeper.snapshot.job(of: "m1") == job())
        await keeper.stop()
    }

    @Test func aLostAnswerIsAskedForAgainWithTheSameKey() async throws {
        let (first, second) = (FakeLink(), FakeLink())
        try await connected(first)
        first.answer(.failure(.unreachable))
        second.answer(.success(.job(job())))
        let key = OrderKey()
        async let answer = keeper.carryOut(stop, key: key)
        try await reconnect(from: first, to: second)

        #expect(try await answer == .job(job()))
        #expect(first.orders.map(\.key) == [key] && second.orders.map(\.key) == [key])
        await keeper.stop()
    }

    // The connection ends, and the next one answers.
    func reconnect(from first: FakeLink, to second: FakeLink) async throws {
        #expect(try await eventually { first.orders.count == 1 })
        first.end()
        connector.answer(second)
        while await clock.nextSleep() != .seconds(2) {}
        clock.advance(by: .seconds(2))
        second.send(.caughtUp)
    }

    @Test(arguments: [Creation.State.stopped, .running, nil])
    func theFirstAnswerComingAgainIsNotNewerThanTheList(state: Creation.State?) async throws {
        let (first, second) = (FakeLink(), FakeLink())
        try await connected(first)
        first.answer(.failure(.unreachable))
        second.answer(.success(.creation(Creation(id: "c1", name: "build", progress: .init(fraction: 0)))))
        // It went on meanwhile, stopped, or is a machine by now.
        let now = state.map { [Creation(id: "c1", name: "build", state: $0, progress: .init(fraction: 0.6))] } ?? []
        second.set(creations: now)
        async let answer = keeper.carryOut(.create(NewMachine(systemID: "debian", name: "build")), key: OrderKey())
        try await reconnect(from: first, to: second)

        _ = try await answer
        #expect(second.orders.count == 1)
        #expect(await keeper.snapshot.creations == now)
        await keeper.stop()
        show.finish()
        for await snapshot in shown { #expect(!snapshot.creations.contains { $0.progress.fraction == 0 }) }
    }

    @Test func aCreationIsShownBeforeItsEventAndReadAfterwards() async throws {
        let link = FakeLink()
        try await connected(link)
        let later = Creation(id: "c1", name: "build", progress: .init(fraction: 0.2))
        link.set(creations: [later])
        link.answer(.success(.creation(Creation(id: "c1", name: "build"))))
        _ = try await keeper.carryOut(.create(NewMachine(systemID: "debian", name: "build")), key: OrderKey())
        #expect(await keeper.snapshot.creations.map(\.id) == ["c1"])
        #expect(try await eventually { await keeper.snapshot.creations == [later] })
        await keeper.stop()
    }

    let isUnderWay = MacFailure.refused(MacProblem(code: MacProblem.idempotencyKeyInUse, title: "Still at it."))

    @Test func anOrderThatIsStillUnderWayIsAskedForAgain() async throws {
        let link = FakeLink()
        try await connected(link)
        link.answer(.failure(isUnderWay), .success(.job(job())))
        let key = OrderKey()
        async let answer = keeper.carryOut(stop, key: key)
        while await clock.nextSleep() != .seconds(1) {}
        #expect(link.orders.count == 1)
        clock.advance(by: .seconds(1))

        #expect(try await answer == .job(job()))
        #expect(link.orders.map(\.key) == [key, key])
        #expect(await keeper.snapshot.jobs == [job()])
        await keeper.stop()
    }

    @Test func anOrderThatStaysUnderWayKeepsItsKeyForThePerson() async throws {
        let link = FakeLink()
        try await connected(link)
        for _ in 0..<200 { link.answer(.failure(isUnderWay)) }
        let key = OrderKey()
        let asked = Task { try await keeper.carryOut(stop, key: key) }
        let time = Task { [clock] in
            while let length = await clock.nextSleep() { clock.advance(by: min(length, .seconds(1))) }
        }

        await #expect(throws: isUnderWay) { _ = try await asked.value }
        time.cancel()
        #expect(isUnderWay.isWithoutAnswer)
        #expect(link.orders.count < 200 && Set(link.orders.map(\.key)) == [key])
        await keeper.stop()
    }

    @Test func anOrderIsNotSentAgainAfterAMinute() async throws {
        let link = FakeLink()
        try await connected(link)
        link.answer(.failure(.unreachable))
        let asked = Task { try await keeper.carryOut(stop, key: OrderKey()) }
        #expect(await clock.nextSleep() == .seconds(60))
        clock.advance(by: .seconds(60))

        await #expect(throws: MacFailure.unreachable) { _ = try await asked.value }
        #expect(link.orders.count == 1)
        await keeper.stop()
    }

    @Test func aRefusalIsNotRepeated() async throws {
        let link = FakeLink()
        try await connected(link)
        let refusal = MacFailure.refused(MacProblem(code: "machineBusy", title: "It is busy."))
        link.answer(.failure(refusal))
        await #expect(throws: refusal) { _ = try await keeper.carryOut(stop, key: OrderKey()) }
        #expect(link.orders.count == 1)
        await keeper.stop()
    }

    @Test func nothingIsSentWithoutAConnection() async throws {
        connector.answer(.noNetwork)
        await keeper.connect()
        _ = try await next { $0.state.failure != nil }
        await #expect(throws: MacFailure.noNetwork) { _ = try await keeper.carryOut(stop, key: OrderKey()) }
        await keeper.stop()
    }

    // MARK: - Jobs

    @Test func jobsAreReadAgainAfterACut() async throws {
        let link = FakeLink()
        link.set(jobs: [job()])
        link.set(creations: [Creation(id: "c1", name: "build")])
        try await connected(link)
        #expect(await keeper.snapshot.job(of: "m1")?.isRunning == true)
        #expect(await keeper.snapshot.creations.map(\.name) == ["build"])

        let problem = MacProblem(code: "machineNotAnswering", title: "The machine doesn’t answer.")
        link.set(jobs: [job(.failed(problem), at: 1)])
        link.send(.job("j1"))
        #expect(try await next { $0.job(of: "m1")?.hasFailed == true }.job(of: "m1")?.problem == problem)
        await keeper.stop()
    }

    @Test func aJobTheMacForgotIsNoFailure() async throws {
        let link = FakeLink(machines: [.init(id: "m1", name: "Debian", state: .stopping)])
        link.set(jobs: [job()])
        try await connected(link)
        link.set(jobs: [])
        link.set(machines: [.init(id: "m1", name: "Debian", state: .off)])
        link.send(.job("j1"))

        let read = try await next { $0.machines?.first?.state == .off }
        #expect(read.jobs.isEmpty && read.job(of: "m1") == nil)
        await keeper.stop()
    }

    @Test func onlyTheLastFailureOfAMachineCounts() {
        var snapshot = MacSnapshot(mac: .sample())
        var failed = job(.failed(nil))
        failed.id = "j0"
        snapshot.jobs = [job(.succeeded), failed]
        #expect(snapshot.job(of: "m1") == nil)
        snapshot.jobs = [failed, job(.succeeded)]
        #expect(snapshot.job(of: "m1") == failed)
    }
}
