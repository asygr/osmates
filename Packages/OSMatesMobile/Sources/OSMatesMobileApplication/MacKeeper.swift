import Foundation
import OSMatesMobileDomain

// Keeps one Mac connected while the app is in front, and what it said last.
actor MacKeeper {
    static let firstDelay = Duration.seconds(2)
    static let longestDelay = Duration.seconds(60)
    // The Mac's key came and the connection ended this often in a row.
    static let endsUntilMaybeRemoved = 3

    // What to read again.
    private struct Needs {
        var details = false
        var machines = false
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
    private var delay = MacKeeper.firstDelay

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

    func read<Value: Sendable>(
        _ body: @Sendable (any MacLink) async throws(MacFailure) -> Value
    ) async throws(MacFailure) -> Value {
        guard let link else { throw snapshot.state.failure ?? .unreachable }
        return try await body(link)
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
            needs = Needs(details: true, machines: true)
            needsRead()
        case .resync:
            snapshot.machines = nil
            snapshot.isCurrent = false
            snapshot.changes = [:]
        case .machine(let id):
            if let id { snapshot.changes[id, default: 0] += 1 }
            needs.machines = true
            needsRead()
        case .mac:
            needs.details = true
            needsRead()
        case .stopping, .nothing: break
        }
        if let id = event.id { lastEventID = id }
    }

    private func readAgain(_ link: any MacLink) async throws(MacFailure) {
        let needs = needs
        self.needs = Needs()
        if needs.details { try await readDetails(link) }
        if needs.machines { try await readMachines(link) }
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
        await changed(snapshot)
    }

    private func set(_ state: ConnectionState) async {
        guard snapshot.state != state else { return }
        snapshot.state = state
        if !state.isConnected { snapshot.isCurrent = false }
        await changed(snapshot)
    }
}
