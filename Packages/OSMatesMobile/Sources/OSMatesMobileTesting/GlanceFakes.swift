import Foundation
import OSMatesMobileApplication
import OSMatesMobileDomain
import Synchronization

public actor MemoryGlances: GlanceStore {
    public private(set) var saved: [Glance] = []

    public init() {}

    public func load() -> Glance { saved.last ?? Glance() }
    public func save(_ glance: Glance) { saved.append(glance) }
}

extension WatchIntroduction {
    public static func sample(_ id: String = "watch") -> WatchIntroduction {
        WatchIntroduction(id: id, name: "Apple Watch", tlsKey: Data([1]), answerKey: Data([2]), sealingKey: Data([3]))
    }
}

// Both ends of the way between an iPhone and its Watch, as a test plays the other one.
public final class FakeWatchLink: WatchLinking, PhoneLinking {
    private struct State {
        var link: WatchLinkState
        var sent: WatchMacs?
        var introduced: [WatchIntroduction] = []
    }

    private let state: Mutex<State>
    private let links: AsyncStream<WatchLinkState>
    private let link: AsyncStream<WatchLinkState>.Continuation
    private let arrivals: AsyncStream<WatchMacs>
    private let arrival: AsyncStream<WatchMacs>.Continuation

    public init(_ link: WatchLinkState = .noWatch, sent: WatchMacs? = nil) {
        state = Mutex(State(link: link, sent: sent))
        (links, self.link) = AsyncStream.makeStream()
        (arrivals, arrival) = AsyncStream.makeStream()
        self.link.yield(link)
    }

    public func change(to state: WatchLinkState) { link.yield(state) }
    public func arrive(_ macs: WatchMacs) { arrival.yield(macs) }
    public var lastSent: WatchMacs? { state.withLock { $0.sent } }
    public var introduced: [WatchIntroduction] { state.withLock { $0.introduced } }

    public func states() -> AsyncStream<WatchLinkState> { links }
    public func sent() async -> WatchMacs? { lastSent }
    public func send(_ macs: WatchMacs) async throws { state.withLock { $0.sent = macs } }
    public func introduce(_ watch: WatchIntroduction) async throws { state.withLock { $0.introduced.append(watch) } }
    public func macs() -> AsyncStream<WatchMacs> { arrivals }
}
