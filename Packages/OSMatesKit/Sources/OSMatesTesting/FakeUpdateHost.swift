import Foundation
import OSMatesApplication
import OSMatesDomain
import Synchronization

// osmatesd's side of an update as a test scripts it: its identity, what a message of another build makes of it, and the
// announcements of workers of another build (ADR-0093).
public final class FakeUpdateHost: UpdateHost {
    public struct Drain: Sendable {
        public let choices: [String: UpdateChoice]
        public let application: String
        public let unattended: Bool
        public let caller: String
    }

    private struct State {
        var identity: ServiceIdentity
        var plan = UpdatePlan(phase: .serving, room: 1 << 40, items: [])
        var announcements: [ForeignWorker] = []
        var drains: [Drain] = []
    }

    private let state: Mutex<State>

    public init(
        identity: ServiceIdentity = ServiceIdentity(
            build: AppBuild(version: "0.2.0", signature: "aaaa1111"), application: "/Applications/OSMates.app",
            processIdentifier: 1, phase: .serving)
    ) {
        state = Mutex(State(identity: identity))
    }

    public var announcements: [ForeignWorker] { state.withLock { $0.announcements } }

    public var drains: [Drain] { state.withLock { $0.drains } }

    public func identity() async -> ServiceIdentity {
        state.withLock { $0.identity }
    }

    public func plan() async -> UpdatePlan {
        state.withLock { $0.plan }
    }

    public func drain(
        _ choices: [String: UpdateChoice], application: String, unattended: Bool, caller: String
    ) async throws -> UpdatePlan {
        state.withLock { state in
            state.drains.append(
                Drain(choices: choices, application: application, unattended: unattended, caller: caller))
            return state.plan
        }
    }

    public func bringBackStatus() async -> [BringBack] {
        []
    }

    public func noteOtherBuild(_ build: String) async -> ServiceIdentity {
        state.withLock { $0.identity }
    }

    public func announce(_ worker: ForeignWorker, control: any ForeignControl) async {
        state.withLock { $0.announcements.append(worker) }
    }

    public func noteAppRequest() async {}
}
