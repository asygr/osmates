import Foundation
import OSMatesMobileDomain

// Keeps one Mac connected while the app is in front, and what it said last.
actor MacKeeper {
    static let firstDelay = Duration.seconds(2)
    static let longestDelay = Duration.seconds(60)
    // The Mac's key came and the connection ended this often in a row.
    static let endsUntilMaybeRemoved = 3
    // How long after it was asked for an order may still arrive.
    static let orderLifetime = Duration.seconds(60)
    static let orderPause = Duration.seconds(1)

    // What to read again.
    private struct Needs {
        var details = false
        var machines = false
        var creations = false
        var questions = false
        var allJobs = false
        var jobs: Set<String> = []
    }

    private let connector: any MacConnecting
    private let clock: any Clock<Duration>
    private let now: @Sendable () -> Date
    private let changed: @Sendable (MacSnapshot) async -> Void

    private(set) var snapshot: MacSnapshot
    private var run: Task<Void, Never>?
    private var link: (any MacLink)?
    private var lastEventID: String?
    private var endsAfterKey = 0
    private var needs = Needs()
    private var needsRead: AsyncStream<Void>.Continuation?
    private var delay = MacKeeper.firstDelay
    private var connectionWatchers: [UUID: AsyncStream<Int>.Continuation] = [:]

    init(
        mac: PairedMac, connector: any MacConnecting, clock: any Clock<Duration>, now: @escaping @Sendable () -> Date,
        changed: @escaping @Sendable (MacSnapshot) async -> Void
    ) {
        snapshot = MacSnapshot(mac: mac)
        self.connector = connector
        self.clock = clock
        self.now = now
        self.changed = changed
    }

    // Drops the connection there is and tries at once.
    func connect() {
        let failure = snapshot.state.failure
        replaceRun { keeper in
            await keeper.set(.connecting(after: failure))
            await keeper.keepConnected()
        }
    }

    func pause() {
        replaceRun { await $0.set(.paused) }
    }

    func stop() async {
        replaceRun { _ in }
        await run?.value
    }

    // One run after the other: the new one waits until the old one has let go of its connection.
    private func replaceRun(_ body: @escaping @Sendable (isolated MacKeeper) async -> Void) {
        let old = run
        old?.cancel()
        link?.close()
        link = nil
        run = Task {
            await old?.value
            guard !Task.isCancelled else { return }
            await body(self)
        }
    }

    var openLink: (any MacLink)? { snapshot.state.isConnected ? link : nil }

    func read<Value: Sendable>(
        _ body: @Sendable (any MacLink) async throws(MacFailure) -> Value
    ) async throws(MacFailure) -> Value {
        guard let link else { throw snapshot.state.failure ?? .unreachable }
        return try await body(link)
    }

    // For work that takes longer than a page: it ends with the connection.
    func currentLink() throws(MacFailure) -> any MacLink {
        guard let link else { throw snapshot.state.failure ?? .unreachable }
        return link
    }

    // MARK: - Orders

    // An order whose answer got lost is sent once more with its key, so the Mac answers and doesn't do it twice.
    func carryOut(_ order: MacOrder, key: OrderKey) async throws(MacFailure) -> OrderAnswer {
        let (connections, continuation) = AsyncStream.makeStream(of: Int.self)
        let id = UUID()
        connectionWatchers[id] = continuation
        let timer = Task { [clock] in
            try? await clock.sleep(for: Self.orderLifetime)
            continuation.finish()
        }
        defer {
            timer.cancel()
            connectionWatchers[id] = nil
        }
        var isRepeat = false
        while true {
            let connection = snapshot.connection
            // Without a connection nothing was sent.
            guard let link else { throw snapshot.state.failure ?? .unreachable }
            let failure: MacFailure
            do throws(MacFailure) {
                let answer = try await link.carryOut(order, key: key)
                await took(answer, isRepeat: isRepeat)
                return answer
            } catch {
                failure = error
            }
            guard failure.isWithoutAnswer, !Task.isCancelled else { throw failure }
            isRepeat = true
            let isUnderWay = failure.isRefusal(MacProblem.idempotencyKeyInUse)
            if isUnderWay { try? await clock.sleep(for: Self.orderPause) }
            continuation.yield(snapshot.isCurrent ? snapshot.connection : 0)
            guard await connections.first(where: { isUnderWay ? $0 >= connection : $0 > connection }) != nil else {
                throw failure
            }
        }
    }

    // Shown at once, before the Mac's event comes.
    private func took(_ answer: OrderAnswer, isRepeat: Bool) async {
        switch answer {
        case .job(let job): put(job)
        case .creation(let creation):
            // A repeat gets the first answer again, and the creation has gone on or ended since. The list knows.
            if !isRepeat, !snapshot.creations.contains(where: { $0.id == creation.id }) {
                snapshot.creations.insert(creation, at: 0)
            }
            needs.creations = true
            needsRead?.yield()
        case .done: return
        }
        await changed(snapshot)
    }

    // Shown at once, before the Mac's event comes.
    func took(_ question: AgentQuestion) async {
        guard let index = snapshot.questions.firstIndex(where: { $0.id == question.id }) else { return }
        snapshot.questions[index] = question
        await changed(snapshot)
    }

    private func put(_ job: MacJob) {
        if let index = snapshot.jobs.firstIndex(where: { $0.id == job.id }) {
            // An event may have brought a later state already.
            if snapshot.jobs[index].updatedAt <= job.updatedAt { snapshot.jobs[index] = job }
        } else {
            snapshot.jobs.insert(job, at: 0)
        }
    }

    // MARK: -

    private func keepConnected() async {
        delay = Self.firstDelay
        while !Task.isCancelled {
            var failure: MacFailure?
            do throws(MacFailure) {
                let connection = try await connector.connect(to: snapshot.mac)
                guard !Task.isCancelled else { return connection.link.close() }
                link = connection.link
                await take(connection)
                failure = await follow(connection.link)
                connection.link.close()
                guard !Task.isCancelled else { return }
                link = nil
                // A connection that worked and ended isn't bad news until the next one fails.
                if failure == .unreachable { failure = nil }
            } catch {
                guard !Task.isCancelled else { return }
                failure = counted(error)
            }
            await set(failure.map { .failed($0) } ?? .connecting(after: nil))
            guard failure?.isFinal != true, (try? await clock.sleep(for: delay)) != nil else { return }
            delay = min(delay * 2, Self.longestDelay)
            await set(.connecting(after: failure))
        }
    }

    private func counted(_ failure: MacFailure) -> MacFailure {
        guard failure == .endedAfterKey else {
            endsAfterKey = 0
            return failure
        }
        endsAfterKey += 1
        return endsAfterKey >= Self.endsUntilMaybeRemoved ? .maybeRemoved : .unreachable
    }

    private func take(_ connection: MacConnection) async {
        endsAfterKey = 0
        await apply(connection.details, at: connection.address)
    }

    private func apply(_ details: MacDetails, at address: MacAddress) async {
        let old = snapshot
        snapshot.details = details
        snapshot.mac.name = details.name
        snapshot.mac.appVersion = details.appVersion
        // The Mac says what kind of address it is. One it doesn't know, such as a name in a router, is kept too.
        let named = details.addresses
        let answered =
            named.first { $0.host == address.host && $0.port == address.port } ?? address
        snapshot.mac.lastAddress = answered
        snapshot.mac.addresses = named.contains(answered) ? named : named + [answered]
        snapshot.state = .connected(answered)
        if snapshot != old { await changed(snapshot) }
    }

    // Until the stream ends, and why.
    private func follow(_ link: any MacLink) async -> MacFailure {
        let (reads, needsRead) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
        self.needsRead = needsRead
        defer { self.needsRead = nil }
        let events = link.events(after: lastEventID)
        return await withTaskGroup(of: MacFailure.self) { group in
            group.addTask {
                do {
                    for try await event in events {
                        await self.handle(event) { needsRead.yield() }
                    }
                    return .unreachable
                } catch {
                    return error as? MacFailure ?? .unreachable
                }
            }
            // Beside the stream, so that many events at once are one read.
            group.addTask {
                do {
                    for await _ in reads { try await self.readAgain(link) }
                    return .unreachable
                } catch {
                    return error as? MacFailure ?? .unreachable
                }
            }
            let failure = await group.next() ?? .unreachable
            group.cancelAll()
            return failure
        }
    }

    private func handle(_ event: MacEvent, needsRead: () -> Void) async {
        switch event.change {
        case .caughtUp:
            delay = Self.firstDelay
            snapshot.connection += 1
            // The Mac may have changed between the details and the stream.
            needs = Needs(details: true, machines: true, creations: true, questions: true, allJobs: true)
            needsRead()
        case .resync:
            snapshot.machines = nil
            snapshot.isCurrent = false
            snapshot.changes = [:]
            snapshot.jobs = []
            snapshot.creations = []
            snapshot.questions = []
        case .machine(let id):
            if let id { snapshot.changes[id, default: 0] += 1 }
            needs.machines = true
            needsRead()
        case .mac:
            needs.details = true
            needsRead()
        case .job(let id):
            if let id { needs.jobs.insert(id) } else { needs.allJobs = true }
            needsRead()
        case .creation:
            needs.creations = true
            needsRead()
        case .question:
            needs.questions = true
            needsRead()
        case .stopping, .nothing: break
        }
        if let id = event.id { lastEventID = id }
    }

    private func readAgain(_ link: any MacLink) async throws(MacFailure) {
        var needs = needs
        self.needs = Needs()
        if needs.details { try await readDetails(link) }
        // Before the machines, so that a machine and what goes on with it change together.
        var isChanged = false
        if needs.allJobs {
            snapshot.jobs = try await offered([]) { () throws(MacFailure) in try await link.jobs() }
            isChanged = true
        }
        for id in needs.jobs {
            if try await !isKnown(id, link) { needs.machines = true }
            isChanged = true
        }
        if needs.creations {
            snapshot.creations = try await offered([]) { () throws(MacFailure) in try await link.creations() }
            isChanged = true
        }
        if needs.questions {
            snapshot.questions = try await offered([]) { () throws(MacFailure) in try await link.questions() }
            isChanged = true
        }
        if needs.machines {
            try await readMachines(link)
        } else if isChanged, !Task.isCancelled {
            await changed(snapshot)
        }
    }

    // A Mac that doesn't have this part yet, or keeps it from a Watch, still shows its machines.
    private func offered<Value: Sendable>(
        _ otherwise: Value, _ body: () async throws(MacFailure) -> Value
    ) async throws(MacFailure) -> Value {
        do throws(MacFailure) {
            return try await body()
        } catch {
            guard error.isNotOffered else { throw error }
            return otherwise
        }
    }

    // A job the Mac forgot didn't fail: the machine says how it ended.
    private func isKnown(_ id: String, _ link: any MacLink) async throws(MacFailure) -> Bool {
        do throws(MacFailure) {
            put(try await link.job(id))
            return true
        } catch {
            guard error.isRefusal(MacProblem.noSuchJob) || error.isNotOffered else { throw error }
            snapshot.jobs.removeAll { $0.id == id }
            return false
        }
    }

    private func readDetails(_ link: any MacLink) async throws(MacFailure) {
        let details = try await link.details()
        guard !Task.isCancelled, case .connected(let address) = snapshot.state else { return }
        await apply(details, at: address)
    }

    private func readMachines(_ link: any MacLink) async throws(MacFailure) {
        let machines = try await link.machines()
        guard !Task.isCancelled else { return }
        snapshot.machines = machines
        snapshot.readAt = now()
        snapshot.isCurrent = true
        for watcher in connectionWatchers.values { watcher.yield(snapshot.connection) }
        await changed(snapshot)
    }

    private func set(_ state: ConnectionState) async {
        guard snapshot.state != state else { return }
        snapshot.state = state
        if !state.isConnected { snapshot.isCurrent = false }
        await changed(snapshot)
    }
}

extension MacFailure {
    fileprivate var isNotOffered: Bool {
        isRefusal(MacProblem.noSuchOperation) || isRefusal(MacProblem.callerNotAllowed)
    }
}
