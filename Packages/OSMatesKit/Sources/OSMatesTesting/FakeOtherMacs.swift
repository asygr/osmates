import Foundation
import OSMatesApplication
import OSMatesDomain
import Synchronization

// A Mac that takes machines as a test says.
public final class FakeOtherMacs: OtherMacs {
    public struct State: Sendable {
        public var targets: [ServedMoveTarget] = []
        // What it answers next, in order; the last one is said again.
        public var arrivals: [ArrivalState] = [.taken]
        // How many asks fail as an unreachable Mac's do.
        public var silentAsks = 0
        public var refusal: ServiceFailure?
        public var asked: [(arrival: MachineArrival, key: UUID)] = []
        public var readings = 0
    }

    private let state = Mutex(State())

    public init() {}

    public func withState<Result>(_ body: (inout sending State) -> sending Result) -> sending Result {
        state.withLock(body)
    }

    public func isAny() -> Bool { state.withLock { !$0.targets.isEmpty } }

    public func targets() -> [ServedMoveTarget] { state.withLock { $0.targets } }

    public func ask(_ mac: String, toTake arrival: MachineArrival, key: UUID) throws -> String {
        try state.withLock { state in
            state.asked.append((arrival, key))
            if state.silentAsks > 0 {
                state.silentAsks -= 1
                throw ServiceFailure(explanation: Explanation(problem: "It doesn't answer.", kind: .temporary))
            }
            if let refusal = state.refusal { throw refusal }
            return "arrival-\(Set(state.asked.map(\.key)).count)"
        }
    }

    public func arrival(_ job: String, on mac: String) throws -> ArrivalState {
        state.withLock { state in
            state.readings += 1
            return state.arrivals.count > 1 ? state.arrivals.removeFirst() : state.arrivals[0]
        }
    }
}

public final class FakeMachineMoveStore: MachineMoveStore {
    private let state = Mutex<(moves: [MachineMove], steps: [MachineMove.Step])>(([], []))

    public init(_ moves: [MachineMove] = []) {
        state.withLock { $0.moves = moves }
    }

    // Each step as it was written down, in order.
    public var steps: [MachineMove.Step] { state.withLock { $0.steps } }

    public func moves() -> [MachineMove] { state.withLock { $0.moves } }

    public func save(_ moves: [MachineMove]) {
        state.withLock { state in
            if let step = moves.last?.step, state.steps.last != step { state.steps.append(step) }
            state.moves = moves
        }
    }
}
