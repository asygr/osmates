import Foundation
import OSMatesMobileDomain

// The Macs this device is paired with, each kept connected.
public actor MacLibrary {
    public enum Contents: Hashable, Sendable {
        case loading
        // The list is there and can't be read, so nothing is written over it.
        case unreadable
        case macs([MacSnapshot])
    }

    public enum Removal: Sendable { case fromBoth, fromThisDevice }

    // The newest only: a reader that is late misses nothing it still needs.
    public nonisolated let updates: AsyncStream<Contents>
    private let update: AsyncStream<Contents>.Continuation

    private let store: any MacStore
    private let connector: any MacConnecting
    private let paths: any NetworkPaths
    private let clock: any Clock<Duration>
    private let now: @Sendable () -> Date

    private var contents = Contents.loading
    private var keepers: [String: MacKeeper] = [:]
    private var watch: Task<Void, Never>?
    private var lastPath: NetworkPath?
    private var isPaused = false

    public init(
        store: any MacStore, connector: any MacConnecting, paths: any NetworkPaths,
        clock: any Clock<Duration> = ContinuousClock(), now: @escaping @Sendable () -> Date = { .now }
    ) {
        self.store = store
        self.connector = connector
        self.paths = paths
        self.clock = clock
        self.now = now
        (updates, update) = AsyncStream.makeStream(of: Contents.self, bufferingPolicy: .bufferingNewest(1))
    }

    public func start() async {
        let macs: [PairedMac]
        do {
            macs = try await store.load()
        } catch {
            return show(.unreadable)
        }
        show(.macs(macs.map { MacSnapshot(mac: $0) }))
        for mac in macs { await keep(mac) }
        guard watch == nil else { return }
        let changes = paths.changes()
        watch = Task { [weak self] in
            for await path in changes { await self?.pathChanged(path) }
        }
    }

    public func stop() async {
        watch?.cancel()
        watch = nil
        for keeper in keepers.values { await keeper.stop() }
        keepers = [:]
        update.finish()
    }

    // MARK: - The app's life

    public func enterBackground() async {
        isPaused = true
        for keeper in keepers.values { await keeper.pause() }
    }

    // Also once a system alert is gone, which may have been the one for the local network.
    public func enterForeground() async {
        isPaused = false
        if contents == .unreadable { return await start() }
        for keeper in keepers.values where await !keeper.snapshot.state.isConnected { await keeper.connect() }
    }

    private func pathChanged(_ path: NetworkPath) async {
        defer { lastPath = path }
        guard let lastPath, lastPath != path, !isPaused else { return }
        for keeper in keepers.values { await keeper.connect() }
    }

    // MARK: - Macs

    public var macs: [PairedMac] { snapshots.map(\.mac) }

    // A Mac that is paired again takes its old place.
    public func add(_ mac: PairedMac) async throws {
        guard contents != .unreadable else { throw CocoaError(.fileReadCorruptFile) }
        var macs = macs
        if let index = macs.firstIndex(where: { $0.id == mac.id }) { macs[index] = mac } else { macs.append(mac) }
        try await store.save(macs)
        var snapshots = snapshots
        if let index = snapshots.firstIndex(where: { $0.id == mac.id }) {
            snapshots[index] = MacSnapshot(mac: mac)
        } else {
            snapshots.append(MacSnapshot(mac: mac))
        }
        show(.macs(snapshots))
        await keepers.removeValue(forKey: mac.id)?.stop()
        await keep(mac)
    }

    // The Mac is told where it can be reached. Out of reach, it keeps this device until a person removes it there.
    public func remove(_ id: String) async throws -> Removal {
        let isGoneThere: Bool
        do throws(MacFailure) {
            try await read(id) { link throws(MacFailure) in try await link.removeThisDevice() }
            isGoneThere = true
        } catch {
            isGoneThere = error == .removed
        }
        try await store.save(macs.filter { $0.id != id })
        let keeper = keepers.removeValue(forKey: id)
        show(.macs(snapshots.filter { $0.id != id }))
        await keeper?.stop()
        return isGoneThere ? .fromBoth : .fromThisDevice
    }

    public func retry(_ id: String) async {
        await keepers[id]?.connect()
    }

    public func read<Value: Sendable>(
        _ id: String, _ body: @Sendable (any MacLink) async throws(MacFailure) -> Value
    ) async throws(MacFailure) -> Value {
        guard let keeper = keepers[id] else { throw .unreachable }
        return try await keeper.read(body)
    }

    // `reason` stands beside Touch ID or the passcode when the Mac asks for a proof.
    public func confirming<Value: Sendable>(
        _ reason: String, on id: String, _ body: @Sendable (any MacLink) async throws(MacFailure) -> Value
    ) async throws(MacFailure) -> Value {
        do {
            return try await Confirming.$reason.withValue(reason) { try await read(id, body) }
        } catch {
            throw error as? MacFailure ?? .unreachable
        }
    }

    public func carryOut(
        _ order: MacOrder, on id: String, key: OrderKey, reason: String = ""
    ) async throws(MacFailure) -> OrderAnswer {
        guard let keeper = keepers[id] else { throw .unreachable }
        do {
            return try await Confirming.$reason.withValue(reason) { try await keeper.carryOut(order, key: key) }
        } catch {
            throw error as? MacFailure ?? .unreachable
        }
    }

    // MARK: -

    private var snapshots: [MacSnapshot] {
        if case .macs(let snapshots) = contents { snapshots } else { [] }
    }

    private func keep(_ mac: PairedMac) async {
        let keeper = MacKeeper(mac: mac, connector: connector, clock: clock, now: now) { [weak self] snapshot in
            await self?.take(snapshot)
        }
        keepers[mac.id] = keeper
        if isPaused { await keeper.pause() } else { await keeper.connect() }
    }

    private func take(_ snapshot: MacSnapshot) async {
        var snapshots = snapshots
        guard keepers[snapshot.id] != nil, let index = snapshots.firstIndex(where: { $0.id == snapshot.id }) else {
            return
        }
        let isNew = snapshots[index].mac != snapshot.mac
        snapshots[index] = snapshot
        show(.macs(snapshots))
        // A list that can't be written now is written after the next connect.
        if isNew { try? await store.save(snapshots.map(\.mac)) }
    }

    private func show(_ contents: Contents) {
        self.contents = contents
        update.yield(contents)
    }
}
