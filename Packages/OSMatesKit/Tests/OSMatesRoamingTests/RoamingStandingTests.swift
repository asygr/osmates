import Foundation
import OSMatesApplication
import OSMatesDomain
import OSMatesTesting
import Testing

@testable import OSMatesImages

// Whether the disks on Studio are the machine's, in every standing a Mac can have with one, by every request: none but a
// confirmed forced move makes older disks the machine's, or loses the newest checkpoint of a machine whose newest disks
// aren't there (ADR-0260 point 12).
@Suite(.timeLimit(.minutes(1))) struct RoamingStandingTests {
    typealias Mac = RoamingTests.Mac
    typealias Machines = RoamingMachineTests

    static let roamingID = String(repeating: "ab", count: 16)
    static let pointerKey = Machines.pointerKey(roamingID)

    // How Studio came to its standing. Its disks hold 1 or 2, and what Air did since 3.
    enum Setup: CaseIterable {
        case here, checkpointWhoseAnswerWasLost
        case enableThatNeverSentItsPointer, enableWhoseAnswerWasLost
        case parkThatStopped, parkWhoseAnswerWasLost
        case moveThatStopped, moveWhoseAnswerWasLost, backupPutBack, bundlePutBackOverAStoppedMove
        case parked, parkedWhileAirHasIt, copied
        case fork

        var standing: RoamingStanding {
            switch self {
            case .here, .checkpointWhoseAnswerWasLost: .here
            case .enableThatNeverSentItsPointer, .enableWhoseAnswerWasLost: .enabling
            case .parkThatStopped, .parkWhoseAnswerWasLost: .parking
            case .moveThatStopped, .moveWhoseAnswerWasLost, .backupPutBack, .bundlePutBackOverAStoppedMove: .arriving
            case .parked, .parkedWhileAirHasIt, .copied: .parked
            case .fork: .fork
            }
        }

        var place: RoamingMachineStatus.Place {
            switch self {
            case .here, .checkpointWhoseAnswerWasLost: .thisMac
            case .enableThatNeverSentItsPointer, .enableWhoseAnswerWasLost: .enabling
            case .parkThatStopped, .parkWhoseAnswerWasLost, .parked: .parked
            case .moveThatStopped, .moveWhoseAnswerWasLost, .backupPutBack, .bundlePutBackOverAStoppedMove: .moving
            case .parkedWhileAirHasIt, .copied: .anotherMac
            case .fork: .fork
            }
        }

        // The machine's newest disks, and its newest checkpoint's.
        var newest: (disks: UInt8, checkpoint: UInt8?) {
            switch self {
            case .here, .enableWhoseAnswerWasLost: (2, 1)
            case .enableThatNeverSentItsPointer: (2, nil)
            case .checkpointWhoseAnswerWasLost, .parkThatStopped, .parkWhoseAnswerWasLost: (2, 2)
            case .moveThatStopped, .moveWhoseAnswerWasLost, .backupPutBack, .bundlePutBackOverAStoppedMove, .parked,
                .parkedWhileAirHasIt, .copied, .fork:
                (3, 3)
            }
        }
    }

    enum Operation: CaseIterable {
        case start, run, checkpoint, park, enable, disable, disableHere, moveHere, forceMoveHere, removeStore,
            leaveStore
    }

    enum Refusal: Equatable {
        case parked, enableStopped, movedAway, onAnotherMac
        case waits(String)

        init?(_ error: any Error) {
            switch error {
            case ServiceError.roaming(.parked): self = .parked
            case ServiceError.roaming(.enableStopped): self = .enableStopped
            case ServiceError.roaming(.movedAway): self = .movedAway
            case ServiceError.roaming(.onAnotherMac): self = .onAnotherMac
            case ServiceError.roaming(.machinesFirst(let store, let first)):
                self = .waits(RoamingProblem.machinesFirst(store: store, first).description)
            default: return nil
            }
        }
    }

    // ADR-0260 point 12's table.
    static func refusal(of operation: Operation, _ setup: Setup) -> Refusal? {
        switch operation {
        case .start, .run:
            switch setup.standing {
            case .here: nil
            case .enabling: .enableStopped
            case .parking, .arriving, .parked: .parked
            case .fork: .movedAway
            }
        case .checkpoint:
            switch setup.standing {
            case .here: nil
            case .enabling: .enableStopped
            case .parking, .arriving, .parked: .parked
            case .fork: .movedAway
            }
        case .park:
            switch setup.standing {
            case .here, .parking: nil
            case .enabling: .enableStopped
            case .arriving, .parked: .parked
            case .fork: .movedAway
            }
        case .enable, .disable:
            switch setup.standing {
            case .here, .enabling: nil
            case .parking, .arriving, .parked: .parked
            case .fork: .movedAway
            }
        case .disableHere:
            switch setup.standing {
            case .here, .enabling: nil
            case .parking, .arriving, .parked, .fork: .parked
            }
        case .moveHere:
            switch setup {
            case .here, .checkpointWhoseAnswerWasLost, .enableWhoseAnswerWasLost, .parkThatStopped,
                .parkWhoseAnswerWasLost, .moveThatStopped, .moveWhoseAnswerWasLost, .backupPutBack,
                .bundlePutBackOverAStoppedMove, .parked:
                nil
            case .enableThatNeverSentItsPointer: .enableStopped
            case .parkedWhileAirHasIt, .copied, .fork: .onAnotherMac
            }
        case .forceMoveHere:
            setup == .enableThatNeverSentItsPointer ? .enableStopped : nil
        case .removeStore:
            switch setup.standing {
            case .here: .waits("Park or disable box before removing home from this Mac.")
            case .enabling: .waits("Disable box before removing home from this Mac.")
            case .arriving:
                .waits("Move box here again or delete the copy here before removing home from this Mac.")
            case .parking, .parked, .fork: nil
            }
        case .leaveStore:
            switch setup.standing {
            case .here: .waits("Park box before removing this Mac from home.")
            case .enabling: .waits("Disable box before removing this Mac from home.")
            case .arriving: .waits("Move box here again and park it before removing this Mac from home.")
            case .parking, .parked, .fork: nil
            }
        }
    }

    @Test(arguments: Setup.allCases, Operation.allCases)
    func onlyTheMachinesDisksAreEverTheMachines(_ setup: Setup, _ operation: Operation) async throws {
        let scene = try await Scene(setup)
        #expect(try await scene.studio.status().first?.place == setup.place)
        #expect(try scene.standing == setup.standing)

        var refused: Refusal?
        do {
            try await scene.run(operation)
        } catch {
            refused = try #require(Refusal(error), "\(error)")
        }

        #expect(refused == Self.refusal(of: operation, setup))
        for mac in [scene.studio, scene.air] {
            await mac.roaming.historiesEnded()
        }
        let here = try #require(scene.studio.library.machine(scene.id))
        let (disks, checkpoint) = setup.newest
        let standing = try scene.standing
        if here.configuration.roaming == nil || standing == .here || standing == .enabling {
            #expect(here.disks["disk.img"]?.bytes == Machines.disk([disks]).bytes, "\(standing)")
        }
        guard here.configuration.roaming != nil || operation == .disableHere else {
            #expect(scene.fake.keys.allSatisfy { !$0.contains(Self.roamingID) })
            return
        }
        let isSent =
            refused == nil
            && (operation == .checkpoint || operation == .park
                || operation == .enable && setup == .enableThatNeverSentItsPointer)
        guard isSent || checkpoint != nil else { return }
        _ = try await scene.mini.moveHere(Self.roamingID, force: try await scene.mini.status().first?.forced)
        let arrived = scene.mini.library.machine(scene.id)?.disks["disk.img"]?.bytes
        #expect(arrived == Machines.disk([isSent ? disks : checkpoint]).bytes)
    }

    @Test func everyStandingHasASetup() {
        #expect(Set(Setup.allCases.map(\.standing)) == Set(RoamingStanding.allCases))
    }

    // Once the store answers again, a stopped move ends with what Air did, whatever was asked of it meanwhile.
    @Test(arguments: [Operation.enable, .disable, .disableHere, .park, .removeStore])
    func aMoveThatStoppedEndsAfterARefusal(_ operation: Operation) async throws {
        let scene = try await Scene(.moveThatStopped)
        await #expect(throws: ServiceError.self) { try await scene.run(operation) }

        #expect(try await scene.studio.moveHere(Self.roamingID).place == .thisMac)

        #expect(scene.studio.library.machine(scene.id)?.disks["disk.img"]?.bytes == Machines.disk([3]).bytes)
    }

    // The enable's pointer landed without an answer, and the person moved the machine here instead of enabling it again:
    // a later copy of it here, whose disks are old, isn't the enable's.
    @Test func anEnableAMoveHereEndedNeverSendsOldDisksLater() async throws {
        let scene = try await Scene(.enableWhoseAnswerWasLost)
        let a = scene.studio
        #expect(try await a.moveHere("box").place == .thisMac)
        _ = try await a.park("box")
        await a.roaming.historiesEnded()
        try await scene.stopAMove()

        #expect(await Machines.problem { try await a.enable("box") } == .parked(machine: "box"))

        #expect(try await a.moveHere(Self.roamingID).place == .thisMac)
        #expect(a.library.machine(scene.id)?.disks["disk.img"]?.bytes == Machines.disk([3]).bytes)
    }

    // The move here that ended an enable lost its answer too, and a status read its pointer before someone deleted it:
    // the disks here are still the ones from before Air's work.
    @Test(arguments: [Operation.enable, .disable, .disableHere])
    func aStatusThatReadAMoveHeresPointerEndsTheEnable(_ operation: Operation) async throws {
        let scene = try await Scene(.enableWhoseAnswerWasLost)
        try await scene.workOnAir(parks: true)
        scene.loseAnswers()
        _ = await Machines.problem { try await scene.studio.moveHere(Self.roamingID) }
        #expect(try await scene.studio.status().first?.place == .moving)
        scene.fake.delete(at: Self.pointerKey)

        await #expect(throws: ServiceError.roaming(.parked(machine: "box"))) { try await scene.run(operation) }

        #expect(try await scene.studio.moveHere("box").place == .thisMac)
        #expect(scene.studio.library.machine(scene.id)?.disks["disk.img"]?.bytes == Machines.disk([3]).bytes)
    }

    // Studio, Air and Mini with box, each step a request as a person makes it, but for what a backup puts back.
    struct Scene {
        let studio = Mac("Studio", makeRoamingID: { RoamingStandingTests.roamingID })
        let air = Mac("Air")
        let mini = Mac("Mini")
        let fake: FakeS3
        let id: VirtualMachineID

        init(_ setup: Setup) async throws {
            fake = try await Machines.store(studio, air, mini)
            id = Machines.linux("box", on: studio, chunks: [1])
            switch setup {
            case .here:
                _ = try await studio.enable("box")
                await studio.roaming.historiesEnded()
                work(on: studio, 2)
            case .enableThatNeverSentItsPointer:
                let studio = studio
                let enabling = Task {
                    try await studio.roaming.roaming(.enable(machine: "box", store: "home")) { progress in
                        if (progress.fraction ?? 0) > 0 { withUnsafeCurrentTask { $0?.cancel() } }
                    }
                }
                _ = await enabling.result
                #expect(fake.object(at: pointerKey) == nil)
                work(on: studio, 2)
            case .enableWhoseAnswerWasLost:
                loseAnswers()
                _ = await Machines.problem { try await studio.enable("box") }
                work(on: studio, 2)
            case .checkpointWhoseAnswerWasLost:
                _ = try await studio.enable("box")
                await studio.roaming.historiesEnded()
                work(on: studio, 2)
                loseAnswers()
                _ = await Machines.problem { try await studio.checkpoint("box") }
            case .parkWhoseAnswerWasLost:
                _ = try await studio.enable("box")
                await studio.roaming.historiesEnded()
                work(on: studio, 2)
                // Its checkpoint's pointer comes first.
                let fake = fake
                fake.before("PUT", at: pointerKey) {
                    fake.before("PUT", at: pointerKey) { Self.loseAnswers(fake) }
                }
                _ = await Machines.problem { try await studio.park("box") }
            case .parkThatStopped:
                _ = try await studio.enable("box")
                await studio.roaming.historiesEnded()
                work(on: studio, 2)
                studio.library.failPark()
                await #expect(throws: ServiceError.storageFailed("osmatesd stopped")) {
                    try await studio.park("box")
                }
            case .moveThatStopped:
                _ = try await studio.enable("box")
                _ = try await studio.park("box")
                try await stopAMove()
            case .moveWhoseAnswerWasLost:
                _ = try await studio.enable("box")
                _ = try await studio.park("box")
                try await workOnAir(parks: true)
                loseAnswers()
                _ = await Machines.problem { try await studio.moveHere(roamingID) }
            case .backupPutBack:
                _ = try await studio.enable("box")
                await studio.roaming.historiesEnded()
                let backup = (try #require(studio.library.machine(id)), studio.records.all)
                work(on: studio, 3)
                _ = try await studio.checkpoint("box")
                await studio.roaming.historiesEnded()
                studio.library.add(backup.0)
                try studio.records.save(backup.1, device: studio.me)
            case .bundlePutBackOverAStoppedMove:
                _ = try await studio.enable("box")
                await studio.roaming.historiesEnded()
                let backup = try #require(studio.library.machine(id))
                _ = try await studio.park("box")
                try await stopAMove()
                studio.library.add(backup)
            case .parked:
                _ = try await studio.enable("box")
                _ = try await studio.park("box")
                try await workOnAir(parks: true)
            case .parkedWhileAirHasIt:
                _ = try await studio.enable("box")
                _ = try await studio.park("box")
                try await workOnAir(parks: false)
            case .copied:
                _ = try await studio.enable("box")
                _ = try await studio.park("box")
                try await workOnAir(parks: false)
                studio.library.add(try #require(air.library.machine(id)))
                work(on: studio, 1)
            case .fork:
                _ = try await studio.enable("box")
                await studio.roaming.historiesEnded()
                try await workOnAir(parks: false)
            }
        }

        var standing: RoamingStanding {
            get throws {
                RoamingStanding(
                    studio.library.machine(id)?.configuration.roaming, record: studio.record(roamingID),
                    me: try studio.me)
            }
        }

        func run(_ operation: Operation) async throws {
            let box = try #require(studio.library.machine(id)?.configuration)
            switch operation {
            case .start: try await studio.roaming.allowStart(box)
            case .run: try await studio.roaming.noteRun(of: box)
            case .checkpoint: _ = try await studio.checkpoint("box")
            case .park: _ = try await studio.park("box")
            case .enable: _ = try await studio.enable("box")
            case .disable: _ = try await studio.machine(.disable(machine: "box", local: false))
            case .disableHere: _ = try await studio.machine(.disable(machine: "box", local: true))
            case .moveHere: _ = try await studio.moveHere("box")
            case .forceMoveHere:
                _ = try await studio.moveHere("box", force: try await studio.status().first?.forced)
            case .removeStore: _ = try await studio.roaming.roaming(.removeStore("home"))
            case .leaveStore: _ = try await studio.remove(studio)
            }
        }

        // Studio's move back of the machine Air worked in loses the store before its state came.
        func stopAMove() async throws {
            let chunk = try await workOnAir(parks: true)
            studio.chunks.setAvailable(0)
            fake.failNext(Array(repeating: .status(503), count: 4), method: "GET", at: chunk)
            _ = await Machines.problem { try await studio.moveHere(roamingID) }
            #expect(try Machines.pointer(fake, roamingID).mac == (try studio.me))
        }

        // Where the store keeps the chunk Air wrote.
        @discardableResult
        func workOnAir(parks: Bool) async throws -> String {
            await studio.roaming.historiesEnded()
            _ = try await air.moveHere(roamingID, force: try await air.status().first?.forced)
            air.clock.advance(by: .seconds(121))
            work(on: air, 3)
            _ = try await air.checkpoint("box")
            let chunk = try Machines.chunkKey(air, id, fill: 3)
            if parks { _ = try await air.park("box") }
            await air.roaming.historiesEnded()
            return chunk
        }

        private func work(on mac: Mac, _ fill: UInt8) {
            mac.library.change(id) {
                $0.disks["disk.img"] = Machines.disk([fill])
                $0.ranSinceIndex = true
            }
        }

        func loseAnswers() {
            Self.loseAnswers(fake)
        }

        private static func loseAnswers(_ fake: FakeS3) {
            fake.failNext(Array(repeating: .lostAnswer(committed: true), count: 4), method: "PUT", at: pointerKey)
        }
    }
}
