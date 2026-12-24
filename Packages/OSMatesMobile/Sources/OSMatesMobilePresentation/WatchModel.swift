import OSMatesMobileApplication
import OSMatesMobileDomain
import Observation

// The iPhone's Apple Watch, and which Macs know it.
@Observable
public final class WatchModel {
    public private(set) var state = WatchPairing.State()
    // Macs that are being asked.
    public private(set) var asking: Set<String> = []
    public private(set) var failures: [String: MacFailure] = [:]
    private let pairing: WatchPairing
    private var follower: Task<Void, Never>?

    init(_ pairing: WatchPairing) {
        self.pairing = pairing
    }

    func start() {
        guard follower == nil else { return }
        follower = Task { [pairing, weak self] in
            await pairing.start()
            for await state in pairing.updates { self?.state = state }
        }
    }

    func follow() { Task { [pairing] in await pairing.follow() } }

    public var hasWatch: Bool { state.link != .noWatch }

    public func set(_ isKnown: Bool, on macID: String, reason: String) async {
        guard asking.insert(macID).inserted else { return }
        defer { asking.remove(macID) }
        failures[macID] = nil
        do throws(MacFailure) {
            if isKnown {
                try await pairing.add(to: macID, reason: reason)
            } else {
                try await pairing.remove(from: macID)
            }
        } catch {
            if error != .keys(.cancelled) { failures[macID] = error }
        }
    }
}
