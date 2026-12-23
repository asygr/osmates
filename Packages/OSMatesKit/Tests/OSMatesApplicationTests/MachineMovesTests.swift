import Foundation
import OSMatesDomain
import OSMatesExpectations
import OSMatesTesting
import Synchronization
import Testing

@testable import OSMatesApplication

// A move to another Mac leaves the machine on one of the two, whatever ends in between (ADR-0272).
@Suite(.timeLimit(.minutes(1))) struct MachineMovesTests {
    static let send = MachineSend(machine: "dev", mac: "mac-2", macName: "MacBook")
    static let roamingID = "0123456789abcdef0123456789abcdef"

    // This Mac's half: what it was told to do with the machine, and where it has it.
    final class Here: Sendable {
        private let state = Mutex<(place: RoamingMachineStatus.Place, asked: [RoamingRequest])>((.thisMac, []))
        let parkFails: Bool

        init(_ place: RoamingMachineStatus.Place = .thisMac, parkFails: Bool = false) {
            self.parkFails = parkFails
            state.withLock { $0.place = place }
        }

        var asked: [RoamingRequest] { state.withLock { $0.asked } }

        var status: RoamingMachineStatus {
            RoamingMachineStatus(
                store: "home", roamingID: MachineMovesTests.roamingID, machine: "dev",
                place: state.withLock { $0.place })
        }

        func roam(_ request: RoamingRequest) throws -> RoamingMachineStatus {
            try state.withLock { state in
                state.asked.append(request)
                switch request {
                case .park:
                    if parkFails { throw ServiceError.controlFailed("dev didn't suspend.") }
                    state.place = .parked
                default: state.place = .thisMac
                }
            }
            return status
        }
    }

    let macs = FakeOtherMacs()
    let store = FakeMachineMoveStore()

    func moves(_ here: Here, patience: Duration = .seconds(20), store: FakeMachineMoveStore? = nil) -> MachineMoves {
        MachineMoves(
            store: store ?? self.store, macs: macs, timing: .init(patience: patience, pause: .milliseconds(1)),
            place: { _ in here.status }, storeID: { "id of \($0)" })
    }

    func send(_ moves: MachineMoves, _ here: Here, as job: JobID = JobID()) async throws -> RoamingMachineStatus {
        try await moves.send(Self.send, as: job, progress: { _ in }, roam: { try here.roam($0) })
    }

    @Test func parksThenAsksAndForgetsTheMove() async throws {
        let here = Here()
        macs.withState { $0.arrivals = [.running(nil), .taken] }
        let status = try await send(moves(here), here)
        #expect(status.place == .parked && here.asked == [.park(machine: "dev")])
        let asked = macs.withState { $0.asked.map(\.arrival) }
        #expect(asked == [MachineArrival(machine: Self.roamingID, store: "id of home")])
        #expect(store.steps == [.parking, .asking, .arriving] && store.moves().isEmpty)
    }

    @Test func aMacThatIsSilentForAWhileIsAskedAgainWithTheSameKey() async throws {
        let here = Here()
        macs.withState { $0.silentAsks = 3 }
        _ = try await send(moves(here), here)
        let keys = macs.withState { $0.asked.map(\.key) }
        #expect(keys.count == 4 && Set(keys).count == 1)
    }

    @Test func aMacThatForgotTheJobIsAskedAnew() async throws {
        let here = Here()
        macs.withState { $0.arrivals = [.forgotten, .taken] }
        _ = try await send(moves(here), here)
        #expect(Set(macs.withState { $0.asked.map(\.key) }).count == 2)
        #expect(here.asked == [.park(machine: "dev")])
    }

    // It comes back without force, so that a machine the other Mac did take stays there.
    @Test func aRefusalBringsItBackAndSaysWhy() async throws {
        let here = Here()
        macs.withState {
            $0.refusal = ServiceFailure(explanation: Explanation(problem: "The MacBook has no room."))
        }
        let error = await #expect(throws: ServiceFailure.self) { try await send(moves(here), here) }
        #expect(error?.explanation.problem == "The MacBook has no room.")
        #expect(here.asked.last == .moveHere(machine: Self.roamingID, name: nil, volume: nil, force: nil))
        #expect(here.status.place == .thisMac && store.moves().isEmpty)
        #expect(store.steps == [.parking, .asking, .takingBack])
    }

    @Test func aMacThatNeverAnswersEndsTheMove() async throws {
        let here = Here()
        macs.withState { $0.silentAsks = .max }
        await #expect(throws: ServiceFailure.self) { try await send(moves(here, patience: .milliseconds(20)), here) }
        #expect(here.status.place == .thisMac && store.moves().isEmpty)
    }

    @Test func aCancelBringsItBack() async throws {
        let here = Here()
        macs.withState { $0.arrivals = [.running(nil)] }
        let moves = moves(here)
        let sending = Task { try await send(moves, here) }
        try await eventually { macs.withState { $0.readings } > 2 }
        sending.cancel()
        await #expect(throws: CancellationError.self) { try await sending.value }
        #expect(here.status.place == .thisMac && store.moves().isEmpty)
    }

    @Test func oneThatCannotBeParkedStaysHere() async throws {
        let here = Here(parkFails: true)
        await #expect(throws: ServiceError.self) { try await send(moves(here), here) }
        #expect(macs.withState { $0.asked.isEmpty } && store.moves().isEmpty)
    }

    // The next osmatesd goes on from the step that was written down, and parks nothing twice.
    @Test(arguments: MachineMove.Step.allCases) func goesOnAfterARestart(_ step: MachineMove.Step) async throws {
        let job = JobID()
        var move = MachineMove(job: job, send: Self.send, step: step, createdAt: .now)
        if step != .parking { (move.store, move.roamingID) = ("home", Self.roamingID) }
        if step == .arriving { move.arrival = "arrival-1" }
        if step == .takingBack { move.problem = Explanation(problem: "The MacBook has no room.") }
        let store = FakeMachineMoveStore([move])
        let here = Here(.parked)
        let moves = moves(here, store: store)
        #expect(await moves.unfinished() == [move])
        if step == .takingBack {
            await #expect(throws: ServiceFailure.self) { try await send(moves, here, as: job) }
            #expect(here.status.place == .thisMac)
        } else {
            _ = try await send(moves, here, as: job)
            #expect(here.asked.isEmpty)
            let keys = macs.withState { $0.asked.map(\.key) }
            #expect(keys == (step == .arriving ? [] : [move.key]))
        }
        #expect(store.moves().isEmpty)
    }
}
