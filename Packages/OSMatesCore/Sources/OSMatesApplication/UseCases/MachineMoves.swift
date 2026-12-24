import Foundation
import OSMatesDomain

// Moves to other Macs, each written down before its next step, so that the next osmatesd goes on with it (ADR-0272).
public actor MachineMoves {
    public typealias Roam = @Sendable (RoamingRequest) async throws -> RoamingMachineStatus

    public struct Timing: Sendable {
        // How long the other Mac may be silent before the machine goes back, and the pause between two tries.
        public var patience: Duration
        public var pause: Duration

        public init(patience: Duration = .seconds(10 * 60), pause: Duration = .seconds(5)) {
            self.patience = patience
            self.pause = pause
        }
    }

    private let store: any MachineMoveStore
    private let macs: any OtherMacs
    // Where this Mac last knew the machine to be, by its name or ID in the store.
    private let place: @Sendable (String) async -> RoamingMachineStatus?
    private let storeID: @Sendable (String) async throws -> String
    private let timing: Timing

    public init(
        store: any MachineMoveStore, macs: any OtherMacs, timing: Timing = Timing(),
        place: @escaping @Sendable (String) async -> RoamingMachineStatus?,
        storeID: @escaping @Sendable (String) async throws -> String
    ) {
        self.store = store
        self.macs = macs
        self.timing = timing
        self.place = place
        self.storeID = storeID
    }

    public func unfinished() -> [MachineMove] {
        (try? store.moves()) ?? []
    }

    public func canSend() async -> Bool { await macs.isAny() }

    public func targets() async throws -> [ServedMoveTarget] {
        try await macs.targets()
    }

    // Ends with the machine on the other Mac, or back on this one with why.
    func send(
        _ send: MachineSend, as job: JobID, progress: @escaping FileTransfers.Progress, roam: @escaping Roam
    ) async throws -> RoamingMachineStatus {
        var move = try store.moves().first { $0.job == job } ?? MachineMove(job: job, send: send, createdAt: .now)
        try keep(move)
        if move.step == .parking {
            do {
                try await park(&move, roam: roam)
            } catch {
                // Nothing went to the store under this Mac's name but a checkpoint, and the machine is still here.
                if await place(send.machine)?.place != .parked { try forget(move) }
                throw error
            }
        }
        if move.step != .takingBack {
            do {
                try await handOver(&move, progress: progress)
                try forget(move)
                return try await left(move)
            } catch {
                move.problem = Task.isCancelled ? nil : Explanation(error)
                move.step = .takingBack
                try keep(move)
            }
        }
        await progress(JobProgress(message: "Taking \(host: send.machine) back"))
        // A cancel ends the hand-over and not the way back.
        let back = move
        _ = try await Task { try await self.takeBack(back, roam: roam) }.value
        try forget(move)
        guard let problem = move.problem else { throw CancellationError() }
        throw ServiceFailure(explanation: problem)
    }

    private func park(_ move: inout MachineMove, roam: Roam) async throws {
        let known = await place(move.send.machine)
        let parked: RoamingMachineStatus
        if let known, known.place == .parked {
            parked = known
        } else {
            parked = try await roam(.park(machine: move.send.machine))
        }
        move.store = parked.store
        move.roamingID = parked.roamingID
        move.step = .asking
        try keep(move)
    }

    private func handOver(_ move: inout MachineMove, progress: FileTransfers.Progress) async throws {
        guard let store = move.store, let roamingID = move.roamingID else {
            throw ServiceError.storageFailed("A move's record names no store.")
        }
        let mac = move.send.mac
        while true {
            try Task.checkCancellation()
            if move.step == .asking { try await ask(&move, of: mac, for: roamingID, in: store, progress) }
            guard let job = move.arrival else {
                throw ServiceError.storageFailed("A move's record names no arrival.")
            }
            switch try await patiently({ try await self.macs.arrival(job, on: mac) }) {
            case .running(let step): if let step { await progress(step) }
            case .taken: return
            case .failed(let problem): throw ServiceFailure(explanation: problem)
            // Asked anew, it goes on with what it has.
            case .forgotten:
                move.key = UUID()
                move.step = .asking
                try keep(move)
                try await Task.sleep(for: timing.pause)
            }
        }
    }

    private func ask(
        _ move: inout MachineMove, of mac: String, for roamingID: String, in store: String,
        _ progress: FileTransfers.Progress
    ) async throws {
        await progress(JobProgress(message: "Asking \(host: move.send.macName) to take it"))
        let arrival = MachineArrival(machine: roamingID, store: try await storeID(store), volume: move.send.volume)
        let key = move.key
        move.arrival = try await patiently { try await self.macs.ask(mac, toTake: arrival, key: key) }
        move.step = .arriving
        try keep(move)
    }

    // A Mac that restarts or changes its network answers again within a few minutes.
    private func patiently<Answer: Sendable>(_ ask: @Sendable () async throws -> Answer) async throws -> Answer {
        let deadline = ContinuousClock.now + timing.patience
        while true {
            do {
                return try await ask()
            } catch let error
                where Explanation(error).kind == .temporary && ContinuousClock.now < deadline && !Task.isCancelled
            {
                try await Task.sleep(for: timing.pause)
            }
        }
    }

    // Without force: a machine the other Mac did take stays there, and the store says so.
    private func takeBack(_ move: MachineMove, roam: Roam) async throws -> RoamingMachineStatus {
        let machine = move.roamingID ?? move.send.machine
        do {
            return try await roam(.moveHere(machine: machine, name: nil, volume: nil, force: nil))
        } catch {
            // It is parked, with a way back that a person can take.
            try forget(move)
            throw error
        }
    }

    private func left(_ move: MachineMove) async throws -> RoamingMachineStatus {
        if let status = await place(move.roamingID ?? move.send.machine) { return status }
        throw ServiceError.noSuchMachine(move.send.machine)
    }

    private func keep(_ move: MachineMove) throws {
        try store.save(store.moves().filter { $0.job != move.job } + [move])
    }

    private func forget(_ move: MachineMove) throws {
        try store.save(store.moves().filter { $0.job != move.job })
    }
}
