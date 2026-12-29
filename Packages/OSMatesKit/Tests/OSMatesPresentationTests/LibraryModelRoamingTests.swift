import Foundation
import OSMatesApplication
import OSMatesDomain
import OSMatesExpectations
import OSMatesPresentation
import OSMatesTesting
import Synchronization
import Testing

// A roaming machine's checkpoint, park and move here from the library: jobs followed to their end, a forced move only
// after the person's yes with the pointer read again, and a failure reported for a job started here (ADR-0260 point 23).
extension LibraryModelTests {
    func roamingModel(_ roaming: ScriptedRoamingService, jobs: RoamJobs) -> LibraryModel {
        let model = LibraryModel(
            service: service, jobs: jobs, reconnections: reconnections, ssh: ssh.setup(), timing: Self.modelTiming,
            activation: activation.activation, roaming: roaming)
        model.isShown = true
        return model
    }

    // `dev` roams here through "home", or waits in it as `place` says.
    func roamingMachine(_ place: RoamingMachineStatus.Place, problem: Explanation? = nil) async throws {
        var machine = try await machine("dev")
        machine.roaming = MachineRoaming(store: "home", roamingID: "r1", mac: "me")
        try await store.update(machine)
        await supervisor.followRoaming(
            with: KeptPlace(
                RoamingMachineStatus(store: "home", roamingID: "r1", machine: "dev", place: place, problem: problem)))
    }

    static func away(_ place: RoamingMachineStatus.Place, sequence: UInt64? = 4) -> RoamingMachineStatus {
        RoamingMachineStatus(
            store: "home", roamingID: "r1", machine: "dev", place: place, mac: "ab12", macName: "Studio",
            sequence: sequence, checkpointAt: .now)
    }

    @Test func aCheckpointRunsAsAJobAndItsRowClearsAtTheEnd() async throws {
        try await roamingMachine(.thisMac)
        let jobs = RoamJobs()
        let model = roamingModel(ScriptedRoamingService(), jobs: jobs)
        let running = try await run(model)
        let entry = try #require(item(model, "dev"))
        #expect(entry.actions.allows(.checkpoint) && entry.actions.refusal(of: .makeTemplate) == .roams)

        await model.checkpoint(entry)

        #expect(jobs.started == [.roam(.checkpoint(machine: "dev"))])
        #expect(item(model, "dev")?.roam == nil && model.failure == nil)
        running.cancel()
    }

    // Machine Settings > General says these failures in place, so the library's alert doesn't.
    @Test func roamingStartsAndStopsAsJobsWhoseFailureMachineSettingsSays() async throws {
        _ = try await machine("dev")
        let jobs = RoamJobs(ending: .failed, times: 1)
        let model = roamingModel(ScriptedRoamingService(), jobs: jobs)
        let running = try await run(model)
        let entry = try #require(item(model, "dev"))

        let refused = await model.roam(entry, through: "home")
        let stopped = await model.stopRoaming(entry, local: true)

        #expect(
            jobs.started == [
                .roam(.enable(machine: "dev", store: "home")), .roam(.disable(machine: "dev", local: true)),
            ])
        #expect(refused != nil && stopped == nil && model.failure == nil)
        running.cancel()
    }

    @Test func aFailedParkIsReported() async throws {
        try await roamingMachine(.thisMac)
        let jobs = RoamJobs(ending: .failed)
        let model = roamingModel(ScriptedRoamingService(), jobs: jobs)
        let running = try await run(model)

        await model.park(try #require(item(model, "dev")))

        #expect(model.failure?.action == .park && model.failure?.machine == "dev")
        running.cancel()
    }

    @Test func aParkedMachineMovesHereWithoutAQuestion() async throws {
        try await roamingMachine(.parked)
        let jobs = RoamJobs()
        let model = roamingModel(ScriptedRoamingService(), jobs: jobs)
        let running = try await run(model)
        let entry = try #require(item(model, "dev"))
        #expect(entry.status.phase == .away(.parked) && !entry.actions.allows(.start))

        await model.moveHere(entry) { _ in
            Issue.record("no question for a parked machine")
            return false
        }

        #expect(jobs.started == [.roam(.moveHere(machine: "r1", name: nil, volume: nil, force: nil))])
        running.cancel()
    }

    // The question names the pointer as a fresh read gives it, and the force carries that Mac and sequence.
    @Test func oneOnAnotherMacMovesOnlyAfterTheQuestion() async throws {
        try await roamingMachine(.anotherMac)
        let roaming = ScriptedRoamingService()
        roaming.answer(.status(machine: "r1"), with: .machines([Self.away(.anotherMac, sequence: 7)]))
        let jobs = RoamJobs()
        let model = roamingModel(roaming, jobs: jobs)
        let running = try await run(model)
        let entry = try #require(item(model, "dev"))

        await model.moveHere(entry) { _ in false }
        #expect(jobs.started.isEmpty)

        let asked = Mutex<[UInt64?]>([])
        await model.moveHere(entry) { status in
            asked.withLock { $0.append(status.sequence) }
            return true
        }
        let force = RoamingPointer.Force(mac: "ab12", sequence: 7)
        #expect(asked.withLock { $0 } == [7])
        #expect(jobs.started == [.roam(.moveHere(machine: "r1", name: nil, volume: nil, force: force))])
        running.cancel()
    }

    // A move here that stopped goes on from the library, as `roam move-here` does, with no question.
    @Test func aMoveThatStoppedGoesOnWithoutAQuestion() async throws {
        try await roamingMachine(.moving)
        let roaming = ScriptedRoamingService()
        roaming.answer(.status(machine: "r1"), with: .machines([Self.away(.moving)]))
        let jobs = RoamJobs()
        let model = roamingModel(roaming, jobs: jobs)
        let running = try await run(model)
        let entry = try #require(item(model, "dev"))
        #expect(entry.status.phase == .away(.arriving) && entry.actions.allows(.moveHere))

        await model.moveHere(entry) { _ in
            Issue.record("no question for a move that goes on")
            return false
        }

        #expect(jobs.started == [.roam(.moveHere(machine: "r1", name: nil, volume: nil, force: nil))])
        running.cancel()
    }

    // A pointer that doesn't verify moves only by force, from a parked copy too, after the question, which names the
    // newest checkpoint that verifies. osmatesd takes that checkpoint, so the force names no Mac or sequence.
    @Test func aPointerThatDoesntVerifyMovesByForceAfterTheQuestion() async throws {
        let roaming = ScriptedRoamingService()
        var unverified = Self.away(.anotherMac)
        unverified.mac = nil
        unverified.macName = nil
        unverified.unverified = .init(sequence: 3, madeAt: .now)
        roaming.answer(.status(machine: "r1"), with: .machines([unverified]))
        let jobs = RoamJobs()
        let model = roamingModel(roaming, jobs: jobs)
        let running = try await run(model)
        var parked = Self.away(.parked)
        parked.unverified = unverified.unverified

        let asked = Mutex<[UInt64?]>([])
        let outcome = await model.moveHere(parked, name: nil, volume: nil) { status in
            asked.withLock { $0.append(status.unverified?.sequence) }
            return true
        }

        guard case .moved = outcome else {
            Issue.record("\(outcome)")
            return
        }
        #expect(asked.withLock { $0 } == [3])
        let force = RoamingPointer.Force(mac: "", sequence: 0)
        #expect(jobs.started == [.roam(.moveHere(machine: "r1", name: nil, volume: nil, force: force))])
        running.cancel()
    }

    // One this Mac has by the time it is read again, its pointer verified or not, doesn't move, and the sheet lists it
    // no more: its status offers Roam Again, which keeps its disks here.
    @Test(arguments: [RoamingMachineStatus.Place.thisMac, .enabling], [true, false])
    func oneThisMacHasMeanwhileDoesntMove(_ place: RoamingMachineStatus.Place, verifies: Bool) async throws {
        let roaming = ScriptedRoamingService()
        roaming.answer(.status(machine: nil), with: .machines([Self.away(.anotherMac)]))
        let jobs = RoamJobs()
        let model = roamingModel(roaming, jobs: jobs)
        let running = try await run(model)
        let sheet = MoveHereModel(library: model)
        await sheet.load()
        sheet.selection = "r1"
        var here = Self.away(place)
        here.unverified = verifies ? nil : .init(sequence: 3, madeAt: .now)
        roaming.answer(.status(machine: "r1"), with: .machines([here]))
        roaming.answer(.status(machine: nil), with: .machines([here]))

        await sheet.moveHere { _ in
            Issue.record("no question for a machine this Mac has")
            return true
        }

        #expect(jobs.started.isEmpty && !sheet.isDone && sheet.problem == nil)
        #expect(sheet.machines.isEmpty && sheet.chosen == nil)
        running.cancel()
    }

    // osmatesd's `onAnotherMac`: another Mac wrote the pointer between the read and the write.
    @Test func aPointerTakenMeanwhileAsksAgainWithItsNewSequence() async throws {
        try await roamingMachine(.parked)
        let roaming = ScriptedRoamingService()
        roaming.answer(.status(machine: "r1"), with: .machines([Self.away(.anotherMac, sequence: 9)]))
        let taken = Explanation(problem: "dev is on Studio.", actions: [.moveHere(machine: "dev", force: true)])
        let jobs = RoamJobs(ending: .failed, failure: taken, times: 1)
        let model = roamingModel(roaming, jobs: jobs)
        let running = try await run(model)

        let asked = Mutex<[UInt64?]>([])
        let outcome = await model.moveHere(Self.away(.parked), name: nil, volume: nil) { status in
            asked.withLock { $0.append(status.sequence) }
            return true
        }

        #expect(asked.withLock { $0 } == [9])
        guard case .moved = outcome else {
            Issue.record("\(outcome)")
            return
        }
        let force = RoamingPointer.Force(mac: "ab12", sequence: 9)
        #expect(jobs.started.last == .roam(.moveHere(machine: "r1", name: nil, volume: nil, force: force)))
        #expect(model.failure == nil)
        running.cancel()
    }

    // Taken again after the second question: the move fails, and the library says so.
    @Test func aPointerTakenTwiceFailsTheMove() async throws {
        try await roamingMachine(.anotherMac)
        let roaming = ScriptedRoamingService()
        roaming.answer(.status(machine: "r1"), with: .machines([Self.away(.anotherMac, sequence: 9)]))
        let taken = Explanation(problem: "dev is on Studio.", actions: [.moveHere(machine: "dev", force: true)])
        let jobs = RoamJobs(ending: .failed, failure: taken)
        let model = roamingModel(roaming, jobs: jobs)
        let running = try await run(model)

        await model.moveHere(try #require(item(model, "dev"))) { _ in true }

        #expect(jobs.started.count == 2)
        #expect(model.failure?.action == .moveHere && model.failure?.machine == "dev")
        running.cancel()
    }

    // What Move Here… takes: not one here or whose first checkpoint hasn't ended, nor a copy with no pointer, and a
    // move that stopped, which goes on.
    @Test func theAwayMachinesAreTheStoresOthers() async throws {
        let roaming = ScriptedRoamingService()
        let here = RoamingMachineStatus(store: "home", roamingID: "r0", machine: "win", place: .thisMac)
        let enabling = RoamingMachineStatus(store: "home", roamingID: "r2", machine: "web", place: .enabling)
        let missing = RoamingMachineStatus(store: "home", roamingID: "r3", machine: "old", place: .missing)
        var stopped = Self.away(.moving)
        stopped.roamingID = "r4"
        roaming.answer(.status(machine: nil), with: .machines([here, Self.away(.parked), enabling, missing, stopped]))
        let model = roamingModel(roaming, jobs: RoamJobs())
        let running = try await run(model)

        await model.refreshRoaming(now: true)

        #expect(model.awayMachines.map(\.roamingID) == ["r1", "r4"])
        let offline = ServiceError.roaming(.storeUnavailable(store: "home", reason: "offline"))
        roaming.fail(.status(machine: nil), with: offline)
        await model.refreshRoaming(now: true)
        #expect(model.awayMachines.map(\.roamingID) == ["r1", "r4"], "a failed read keeps the last answer")
        #expect(model.roamingProblem != nil)
        running.cancel()
    }

    // A machine the library doesn't have takes the checkpoint's name; a failure shows in the sheet while it's open, and
    // in the library's alert once it closed.
    @Test func theMoveHereSheetNamesANewMachineAndSaysItsFailure() async throws {
        let roaming = ScriptedRoamingService()
        var parked = Self.away(.parked)
        parked.machine = nil
        parked.storedName = "Windows 11"
        roaming.answer(.status(machine: nil), with: .machines([parked]))
        let model = roamingModel(roaming, jobs: RoamJobs(ending: .failed))
        let running = try await run(model)
        let sheet = MoveHereModel(library: model)
        await sheet.load()

        sheet.selection = "r1"
        #expect(sheet.needsBundle && sheet.name == "Windows 11" && !sheet.isElsewhere && sheet.canMove)
        await sheet.moveHere { _ in true }
        #expect(sheet.problem != nil && model.failure == nil && !sheet.isDone)

        sheet.isShown = false
        await sheet.moveHere { _ in true }
        #expect(model.failure?.action == .moveHere && model.failure?.machine == "Windows 11")
        running.cancel()
    }

    @Test(arguments: [
        (MachineVolumeActionsTests.drive, true), (MachineVolumeActionsTests.disc, false),
    ])
    func theSheetMovesOnlyToAVolumeThatTakesMachines(_ volume: MachineVolume, _ takes: Bool) async throws {
        let roaming = ScriptedRoamingService()
        var parked = Self.away(.parked)
        parked.machine = nil
        parked.storedName = "Windows 11"
        roaming.answer(.status(machine: nil), with: .machines([parked]))
        await store.addVolume(volume)
        let jobs = RoamJobs()
        let model = roamingModel(roaming, jobs: jobs)
        let running = try await run(model)
        let sheet = MoveHereModel(library: model)
        await sheet.load()
        sheet.selection = "r1"

        sheet.volume = volume.id
        #expect(sheet.volumes.contains(volume) && sheet.chosenVolume?.isStartup == !takes)
        await sheet.moveHere { _ in true }

        let target = takes ? volume.id : nil
        #expect(jobs.started == [.roam(.moveHere(machine: "r1", name: "Windows 11", volume: target, force: nil))])
        running.cancel()
    }

    // One whose pointer doesn't verify is taken, not moved, and downloads nothing ahead, as osmatesd refuses it.
    @Test func theSheetTakesAMachineWhosePointerDoesntVerify() async throws {
        let roaming = ScriptedRoamingService()
        var unverified = Self.away(.parked)
        unverified.roamingID = "r2"
        unverified.unverified = .init(sequence: 3, madeAt: .now)
        roaming.answer(.status(machine: nil), with: .machines([Self.away(.anotherMac), unverified]))
        let model = roamingModel(roaming, jobs: RoamJobs())
        let running = try await run(model)
        let sheet = MoveHereModel(library: model)
        await sheet.load()

        sheet.selection = "r1"
        #expect(sheet.isElsewhere && sheet.canDownloadAhead)
        sheet.selection = "r2"
        #expect(sheet.isElsewhere && !sheet.canDownloadAhead)
        running.cancel()
    }

    // The sheet names the machine by its roamingID: the library's machine holds the job, with its Cancel and Delete…
    // held until it ends.
    @Test func aMoveTheSheetStartsHoldsTheLibrarysMachine() async throws {
        try await roamingMachine(.parked)
        let roaming = ScriptedRoamingService()
        roaming.answer(.status(machine: nil), with: .machines([Self.away(.parked)]))
        let jobs = RoamJobs(holding: true)
        let model = roamingModel(roaming, jobs: jobs)
        let running = try await run(model)
        let sheet = MoveHereModel(library: model)
        await sheet.load()
        sheet.selection = "r1"

        let move = Task { await sheet.moveHere { _ in true } }
        try await observing { item(model, "dev")?.roam?.fraction != nil }
        try await model.reloadListing()

        let entry = try #require(item(model, "dev"))
        #expect(entry.roam?.kind == .moveHere && entry.actions.refusal(of: .delete) == .roamJob)
        await model.cancelRoam(entry)
        await move.value
        #expect(jobs.cancelled.count == 1 && item(model, "dev")?.roam == nil)
        running.cancel()
    }

    // While one surface's roam job runs, no other starts a move or a download ahead of the machine.
    @Test func aMachineWhoseRoamJobRunsDoesntMoveAgain() async throws {
        try await roamingMachine(.parked)
        let roaming = ScriptedRoamingService()
        roaming.answer(.status(machine: nil), with: .machines([Self.away(.parked)]))
        let jobs = RoamJobs(holding: true)
        let model = roamingModel(roaming, jobs: jobs)
        let running = try await run(model)
        let sheet = MoveHereModel(library: model)
        await sheet.load()
        sheet.selection = "r1"
        let move = Task { await sheet.moveHere { _ in true } }
        try await observing { model.roamJob(roamingID: "r1") != nil }

        let again = MoveHereModel(library: model)
        again.selection = "r1"
        let outcome = await model.moveHere(Self.away(.parked), name: nil, volume: nil) { _ in true }
        let prefetched = await model.prefetch(Self.away(.anotherMac))
        await model.moveHere(try #require(item(model, "dev"))) { _ in true }

        #expect(!again.canMove && again.isChosenHeld)
        #expect(prefetched == nil && jobs.started.count == 1)
        if case .stopped = outcome {} else { Issue.record("a second move started: \(outcome)") }
        await sheet.stop()
        await move.value
        running.cancel()
    }

    // A stop osmatesd refuses is told as the job it would have stopped.
    @Test func aRefusedStopIsToldAsItsJob() async throws {
        try await roamingMachine(.thisMac)
        let jobs = RoamJobs(holding: true, refusesCancel: true)
        let model = roamingModel(ScriptedRoamingService(), jobs: jobs)
        let running = try await run(model)
        let entry = try #require(item(model, "dev"))
        let parking = Task { await model.park(entry) }
        try await observing { item(model, "dev")?.roam?.kind == .park }

        await model.cancelRoam(try #require(item(model, "dev")))

        #expect(model.failure?.action == .park && model.failure?.machine == "dev")
        jobs.endHeld()
        await parking.value
        running.cancel()
    }

    // The Move Here sheet's Stop too.
    @Test func aRefusedStopOfAMoveFromTheSheetIsToldAsTheMove() async throws {
        try await roamingMachine(.parked)
        let roaming = ScriptedRoamingService()
        roaming.answer(.status(machine: nil), with: .machines([Self.away(.parked)]))
        let jobs = RoamJobs(holding: true, refusesCancel: true)
        let model = roamingModel(roaming, jobs: jobs)
        let running = try await run(model)
        let sheet = MoveHereModel(library: model)
        await sheet.load()
        sheet.selection = "r1"
        let move = Task { await sheet.moveHere { _ in true } }
        try await observing { model.roamJob(roamingID: "r1") != nil }

        await model.cancelArrival("r1")

        #expect(model.failure?.action == .moveHere && model.failure?.machine == "dev")
        jobs.endHeld()
        await move.value
        running.cancel()
    }

    // What osmatesd knows is wrong with the pointer reaches the Overview, with Roaming Settings… to fix it.
    @Test func theOverviewSaysThePointersProblem() async throws {
        let refused = ServiceError.roaming(.rollbackRefused(store: "home", machine: "dev", held: 4, found: 2))
        try await roamingMachine(.thisMac, problem: refused.explanation)
        let model = roamingModel(ScriptedRoamingService(), jobs: RoamJobs())
        let running = try await run(model)

        let entry = try #require(item(model, "dev"))
        let facts = MachineOverviewFacts(
            entry: entry, ssh: MachineOverviewFacts.SSH(command: "ssh dev", hostName: "dev", byName: true))

        #expect(facts.roamingProblem?.actions == [.roamingSettings(store: "home")])
        running.cancel()
    }

    // A first checkpoint that stopped offers Roam Again on the Overview, which enables the machine again.
    @Test func roamAgainEnablesTheMachineAgain() async throws {
        let stopped = ServiceError.roaming(.enableStopped(store: "home", machine: "dev")).explanation
        try await roamingMachine(.enabling, problem: stopped)
        let jobs = RoamJobs()
        let model = roamingModel(ScriptedRoamingService(), jobs: jobs)
        let running = try await run(model)
        let entry = try #require(item(model, "dev"))
        let facts = MachineOverviewFacts(
            entry: entry, ssh: MachineOverviewFacts.SSH(command: "ssh dev", hostName: "dev", byName: true))
        #expect(facts.roamingProblem?.actions == [.roam(machine: "dev", store: "home")])

        _ = await model.perform(.roam(machine: "dev", store: "home"), onMachine: entry.id)

        #expect(jobs.started == [.roam(.enable(machine: "dev", store: "home"))])
        #expect(model.failure == nil)
        running.cancel()
    }

    // A first checkpoint that stopped stops roaming from the Overview, which Machine Settings can't open for; not while
    // a roam job runs, and not for a machine here, whose Machine Settings opens.
    @Test func aMachineWhoseFirstCheckpointStoppedStopsRoamingFromTheOverview() async throws {
        let stopped = ServiceError.roaming(.enableStopped(store: "home", machine: "dev")).explanation
        try await roamingMachine(.enabling, problem: stopped)
        let jobs = RoamJobs(holding: true)
        let model = roamingModel(ScriptedRoamingService(), jobs: jobs)
        let running = try await run(model)
        let ssh = MachineOverviewFacts.SSH(command: "ssh dev", hostName: "dev", byName: true)
        let entry = try #require(item(model, "dev"))
        #expect(MachineOverviewFacts(entry: entry, ssh: ssh).stopsRoaming)
        #expect(!entry.actions.allows(.openSettings))

        let roaming = Task { await model.roam(entry, through: "home") }
        try await observing { item(model, "dev")?.roam != nil }
        let busy = MachineOverviewFacts(entry: try #require(item(model, "dev")), ssh: ssh)
        #expect(!busy.stopsRoaming && busy.roamingProblem == nil)
        jobs.endHeld()
        _ = await roaming.value

        await supervisor.followRoaming(
            with: KeptPlace(RoamingMachineStatus(store: "home", roamingID: "r1", machine: "dev", place: .thisMac)))
        try await model.reloadListing()
        #expect(!MachineOverviewFacts(entry: try #require(item(model, "dev")), ssh: ssh).stopsRoaming)
        running.cancel()
    }

    // Not Now hides the offer before osmatesd answers, which it may take minutes to, and the library's alert says why
    // a put-off failed. A newer roster's key is another offer.
    @Test func notNowHidesTheOfferAtOnceAndTheLibrarySaysItsFailure() async throws {
        let offer = StoreRecoveryOffer(store: "home", roster: 4)
        settings.setStoreRecoveryOffer(KeptStoreRecoveryOffer(offer))
        let roaming = HeldPutOff()
        let model = LibraryModel(
            service: service, jobs: RoamJobs(), reconnections: reconnections, ssh: ssh.setup(),
            timing: Self.modelTiming, activation: activation.activation, roaming: roaming)
        let running = try await run(model)
        try await observing { model.storeRecoveryOffer == offer }

        let putOff = Task { await model.putOff(offer) }
        try await observing { model.storeRecoveryOffer == nil }
        #expect(await roaming.asked.until { $0 == 1 })
        #expect(model.failure == nil)
        roaming.refuse()
        await putOff.value

        #expect(model.failure?.action == .putOffStoreKey && model.storeRecoveryOffer == nil)
        let newer = StoreRecoveryOffer(store: "home", roster: 5)
        settings.setStoreRecoveryOffer(KeptStoreRecoveryOffer(newer))
        await model.refreshStatus()
        #expect(model.storeRecoveryOffer == newer)
        running.cancel()
    }

    // The roster the person was shown goes with the answer, either way.
    @Test func aStoresRecoveryKeyIsTakenOrPutOffByItsRoster() async throws {
        let roaming = ScriptedRoamingService()
        let offer = StoreRecoveryOffer(store: "home", roster: 4)
        let resealing = RecoveryKeyResealing(resealed: 2, notResealed: ["win"])
        roaming.answer(
            .useRecoveryKey(store: "home", roster: 4),
            with: .rosterChanged(RoamingRosterChange(store: "home", roster: 4, resealing: resealing)))
        let model = roamingModel(roaming, jobs: RoamJobs())

        #expect(try await model.useStoreRecoveryKey(offer) == resealing)
        await model.putOff(offer)

        #expect(
            roaming.requests.suffix(2) == [
                .useRecoveryKey(store: "home", roster: 4), .dismissRecoveryOffer(store: "home", roster: 4),
            ])
    }
}

// osmatesd serving other store requests before a put-off, which then fails.
final class HeldPutOff: RoamingService {
    let asked = CountWatch()
    private let refused = CountWatch()

    func refuse() {
        refused.add()
    }

    func roaming(_ request: RoamingRequest) async throws -> RoamingReply {
        guard case .dismissRecoveryOffer = request else { return .done }
        asked.add()
        _ = await refused.until { $0 == 1 }
        throw ServiceError.invalidInput("no")
    }
}

// The pointer this Mac kept, as osmatesd's roaming gives it to the listing.
struct KeptPlace: RoamingRuns {
    let status: RoamingMachineStatus

    init(_ status: RoamingMachineStatus) {
        self.status = status
    }

    func allowStart(_ machine: MachineConfiguration) async throws {}
    func noteRun(of machine: MachineConfiguration, marksChanges: Bool) async throws -> DiskChanges? { nil }
    func refuseElsewhere(_ machine: MachineConfiguration) async throws {}
    func allowSalvage(of machine: MachineConfiguration) async throws {}
    func kept(_ machine: MachineConfiguration) async -> RoamingMachineStatus? { status }
    func serviceStatus() async -> RoamingServiceStatus {
        RoamingServiceStatus(checkpointsAtShutdown: true, stores: 1)
    }
}

// Roam jobs that end at their first read, `times` of them as scripted and the rest succeeded; or, `holding`, that a
// first read finds halfway and the next waits for, until they're cancelled, unless `refusesCancel`, or `endHeld`.
final class RoamJobs: JobService {
    private struct State {
        var started: [JobRequest] = []
        var cancelled: [JobID] = []
        var halfway: Set<JobID> = []
        var left: Int
    }

    private let state: Mutex<State>
    private let ending: JobState
    private let failure: Explanation?
    private let holding: Bool
    private let refusesCancel: Bool

    init(
        ending: JobState = .succeeded, failure: Explanation? = nil, times: Int = .max, holding: Bool = false,
        refusesCancel: Bool = false
    ) {
        state = Mutex(State(left: times))
        self.ending = ending
        self.failure = failure ?? (ending == .failed ? Explanation(problem: "The store refused it.") : nil)
        self.holding = holding
        self.refusesCancel = refusesCancel
    }

    var started: [JobRequest] { state.withLock { $0.started } }
    var cancelled: [JobID] { state.withLock { $0.cancelled } }

    func endHeld() {
        ends.withLock { $0 = $0.mapValues { $0 == .running ? .succeeded : $0 } }
        endings.add()
    }

    func startJob(_ request: JobRequest, media: HandedSource?) async throws -> JobStatus {
        let id = JobID()
        let scripted = state.withLock { state in
            state.started.append(request)
            state.left -= 1
            return state.left >= 0
        }
        ends.withLock { $0[id] = holding ? .running : scripted ? ending : .succeeded }
        return JobStatus(id: id, kind: .roam, summary: request.summary, machine: request.machine)
    }

    private let ends = Mutex<[JobID: JobState]>([:])
    private let endings = CountWatch()

    private func end(of id: JobID) -> JobState {
        ends.withLock { $0[id] } ?? .succeeded
    }

    func job(_ id: JobID, waiting wait: Duration) async throws -> JobStatus {
        if end(of: id) == .running, state.withLock({ $0.halfway.insert(id).inserted }) {
            return JobStatus(
                id: id, kind: .roam, summary: "", machine: "dev",
                progress: JobProgress(fraction: 0.5, message: "Moving"))
        }
        guard await endings.until({ _ in self.end(of: id) != .running }) else { throw CancellationError() }
        let end = end(of: id)
        return JobStatus(
            id: id, kind: .roam, summary: "", machine: "dev", state: end,
            failure: end == .failed ? failure.map(ServiceFailure.init) : nil)
    }

    func jobOutput(_ id: JobID, stream: GuestOutputStream, at offset: UInt64, length: Int, waiting wait: Duration)
        async throws -> GuestOutputChunk
    {
        throw ServiceError.noSuchJob(id.description)
    }

    func cancelJob(_ id: JobID) async throws {
        if refusesCancel { throw ServiceError.noSuchJob(id.description) }
        state.withLock { $0.cancelled.append(id) }
        ends.withLock { $0[id] = .cancelled }
        endings.add()
    }

    func jobs() async throws -> [JobStatus] { [] }
}
