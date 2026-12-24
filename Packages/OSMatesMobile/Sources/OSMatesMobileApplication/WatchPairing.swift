import Foundation
import OSMatesMobileDomain

public enum WatchLinkState: Hashable, Sendable {
    // An iPad, or an iPhone without an Apple Watch.
    case noWatch
    // OSMates isn't on the Watch.
    case noApp
    // It is, and hasn't made its keys yet.
    case notOpened
    case ready(WatchIntroduction)
}

// The iPhone's side of the way to its Apple Watch. Each side has the other's last word, also after a restart.
public protocol WatchLinking: Sendable {
    // The state now, then each change.
    func states() -> AsyncStream<WatchLinkState>
    func sent() async -> WatchMacs?
    func send(_ macs: WatchMacs) async throws
}

// The Watch's side.
public protocol PhoneLinking: Sendable {
    func introduce(_ watch: WatchIntroduction) async throws
    // What the iPhone said last, then each change.
    func macs() -> AsyncStream<WatchMacs>
}

// Lets the Macs know the Apple Watch of this iPhone. The Watch has keys of its own, and the iPhone vouches for them.
public actor WatchPairing {
    public struct State: Hashable, Sendable {
        public var link = WatchLinkState.noWatch
        // The Macs that know the Watch.
        public var macIDs: Set<String> = []

        public init() {}
    }

    public nonisolated let updates: AsyncStream<State>
    private let update: AsyncStream<State>.Continuation
    private let link: any WatchLinking
    private let library: MacLibrary
    private var state = State()
    private var follower: Task<Void, Never>?
    // The connection over which each Mac was asked for its Watches.
    private var asked: [String: Int] = [:]
    private var sent: WatchMacs?

    public init(link: any WatchLinking, library: MacLibrary) {
        self.link = link
        self.library = library
        (updates, update) = AsyncStream.makeStream(of: State.self, bufferingPolicy: .bufferingNewest(1))
    }

    public func start() {
        guard follower == nil else { return }
        follower = Task { [link, weak self] in
            for await state in link.states() { await self?.take(state) }
        }
    }

    private var watch: WatchIntroduction? { if case .ready(let watch) = state.link { watch } else { nil } }

    private func take(_ new: WatchLinkState) async {
        let old = watch?.id
        state.link = new
        if let watch, watch.id != old {
            sent = await link.sent()
            state.macIDs = sent?.watchID == watch.id ? Set(sent?.macs.map(\.id) ?? []) : []
            asked = [:]
        }
        update.yield(state)
        await follow()
    }

    // With every change of the library. A person can take the Watch away at the Mac too.
    public func follow() async {
        guard let watch, let known = await library.macIDs else { return }
        state.macIDs.formIntersection(known)
        for mac in await library.current where asked[mac.id] != mac.connection {
            asked[mac.id] = mac.connection
            do throws(MacFailure) {
                let watches = try await library.read(mac.id) { link throws(MacFailure) in try await link.watches() }
                guard watch.id == self.watch?.id else { return }
                note(watches.contains { $0.id == watch.id }, mac.id)
            } catch {
                if !error.isRefusal(MacProblem.noSuchOperation) { asked[mac.id] = nil }
            }
        }
        await tell()
    }

    // `reason` stands beside Face ID, Touch ID or the passcode.
    public func add(to macID: String, reason: String) async throws(MacFailure) {
        guard let watch else { throw .unreachable }
        let key = OrderKey()
        _ = try await library.confirming(reason, on: macID) { link throws(MacFailure) in
            try await link.addWatch(watch, key: key)
        }
        note(true, macID)
        await tell()
    }

    public func remove(from macID: String) async throws(MacFailure) {
        guard let watch else { throw .unreachable }
        try await library.read(macID) { link throws(MacFailure) in try await link.removeWatch(watch.id) }
        note(false, macID)
        await tell()
    }

    private func note(_ isKnown: Bool, _ macID: String) {
        if isKnown { state.macIDs.insert(macID) } else { state.macIDs.remove(macID) }
        update.yield(state)
    }

    // The Watch gets the Macs' new addresses too.
    private func tell() async {
        guard let watch else { return }
        let macs = await library.macs.filter { state.macIDs.contains($0.id) }.map { mac in
            var mac = mac
            mac.deviceID = watch.id
            return mac
        }
        let new = WatchMacs(watchID: watch.id, macs: macs)
        guard sent != new else { return }
        // Tried again with the next change.
        guard (try? await link.send(new)) != nil else { return }
        sent = new
    }
}
