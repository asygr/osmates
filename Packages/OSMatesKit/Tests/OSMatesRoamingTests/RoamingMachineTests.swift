import CryptoKit
import Foundation
import OSMatesApplication
import OSMatesDomain
import OSMatesTesting
import Testing

@testable import OSMatesImages

// Roaming machines between Macs of one store, each over the S3 client, a bucket in the test process and a library in
// memory: enable, checkpoint, park, move here, a forced move, races, lost answers, rollbacks and history (ADR-0260
// points 6 to 18 and 25).
@Suite(.timeLimit(.minutes(1))) struct RoamingMachineTests {
    typealias Mac = RoamingTests.Mac

    static let chunk = 1 << 16

    // A Linux machine in `mac`'s library, a chunk for each fill byte: nil is a hole, 0 a chunk of zeros.
    @discardableResult
    static func linux(
        _ name: String, on mac: Mac, chunks: [UInt8?], id: VirtualMachineID = VirtualMachineID()
    ) -> VirtualMachineID {
        let configuration = MachineConfiguration(
            id: id, name: name, operatingSystem: .linux, cpuCount: 2, memorySize: 2 << 30, diskSize: 8 << 30,
            network: .nat(macAddress: .randomLocallyAdministered()), account: GuestAccount(user: "me"))
        mac.library.add(
            FakeRoamingBundles.Machine(
                configuration: configuration, disks: ["disk.img": disk(chunks)],
                files: [RoamingFileName.nvram: Data("nvram".utf8)]))
        return configuration.id
    }

    static func disk(_ chunks: [UInt8?]) -> FakeRoamingBundles.Disk {
        var bytes = Data()
        var holes = Set<UInt64>()
        for (position, fill) in chunks.enumerated() {
            if fill == nil {
                holes.insert(UInt64(position * chunk))
            }
            bytes.append(Data(repeating: fill ?? 0, count: chunk))
        }
        return FakeRoamingBundles.Disk(bytes: bytes, holes: holes)
    }

    static func store(_ macs: Mac...) async throws -> FakeS3 {
        let fake = FakeS3()
        _ = try await RoamingTests.made(fake, by: macs[0])
        for mac in macs.dropFirst() {
            try await RoamingTests.joined(mac, fake, approvedBy: macs[0])
        }
        return fake
    }

    static func problem(_ body: () async throws -> some Any) async -> RoamingProblem? {
        do {
            _ = try await body()
            return nil
        } catch ServiceError.roaming(let problem) {
            return problem
        } catch {
            return nil
        }
    }

    static func pointerKey(_ roamingID: String) -> String {
        RoamingTests.key(RoamingObjectKey.pointer(roamingID))
    }

    static func pointer(_ fake: FakeS3, _ roamingID: String) throws -> RoamingPointer {
        let data = try #require(fake.object(at: pointerKey(roamingID)))
        return try SignedRoamingPointer(json: data).accept(
            in: RoamingTests.chain(fake), roamingID: roamingID, last: .max)
    }

    static func objects(_ fake: FakeS3, _ folder: String) -> [String] {
        fake.keys.filter { $0.contains("/\(folder)/") }
    }

    // MARK: - Moves

    @Test func aMachineMovesThroughAPark() async throws {
        let a = Mac("Studio")
        let b = Mac("Air")
        let fake = try await Self.store(a, b)
        let id = Self.linux("box", on: a, chunks: [1, nil, 0, 2, 1])

        let enabled = try await a.enable("box")
        await a.roaming.historiesEnded()

        #expect(enabled.place == .thisMac && enabled.sequence == 1)
        #expect(Self.objects(fake, "chunks").count == 2)
        #expect(Self.objects(fake, "files").count == 2)
        let aMac = try a.me
        let bMac = try b.me
        #expect(a.library.machine(id)?.configuration.roaming?.mac == aMac)
        #expect(a.awake.states.first == true && !a.awake.prevents)

        let parked = try await a.park("box")

        #expect(parked.place == .parked && parked.sequence == 3)
        let left = try #require(a.library.machine(id))
        #expect(left.keys == nil && left.configuration.roaming?.mac == nil && left.index?.sequence == 2)
        #expect(left.snapshots == [.checkpoint(sequence: 1), .checkpoint(sequence: 2)])
        #expect(try Self.pointer(fake, enabled.roamingID).mac == nil)

        let moved = try await b.moveHere(enabled.roamingID)

        #expect(moved.place == .thisMac && moved.sequence == 4 && moved.machine == "box")
        let arrived = try #require(b.library.machine(id))
        #expect(arrived.disks["disk.img"]?.bytes == left.disks["disk.img"]?.bytes)
        #expect(arrived.files[RoamingFileName.nvram] == Data("nvram".utf8))
        #expect(arrived.snapshots == [.received(sequence: 2)] && arrived.generationIDs == 1)
        #expect(arrived.configuration.roaming?.mac == bMac && arrived.index?.manifest == left.index?.manifest)
        let roster = try RoamingTests.chain(fake).newest
        let kids = roster.macs.map(\.kid) + [try roster.recovery.recipient().kid]
        #expect(Set(arrived.recipients) == Set(kids), "the store's Macs and its recovery recipient")
        #expect(try await a.status().map(\.place) == [.anotherMac])
        #expect(try await b.status().map(\.place) == [.thisMac])
    }

    @Test func aMoveHereFindsTheMachineByTheNameOfItsCheckpoint() async throws {
        let a = Mac("Studio")
        let b = Mac("Air")
        _ = try await Self.store(a, b)
        Self.linux("box", on: a, chunks: [1])
        let roamingID = try await a.enable("box").roamingID
        _ = try await a.park("box")

        let away = try #require(try await b.status().first)
        #expect(away.machine == nil && away.storedName == "box" && away.system == .linux && away.name == "box")

        let moved = try await b.moveHere("box")

        #expect(moved.place == .thisMac && moved.machine == "box")
        let here = try #require(try await a.status().first { $0.roamingID == roamingID })
        #expect(here.machine == "box" && here.storedName == nil, "the library's name, not read from the store")
    }

    // The library's row and Overview take what osmatesd's last read of the pointer found, until a read finds nothing
    // wrong (ADR-0260 point 23).
    @Test func theKeptStatusCarriesTheLastReadsProblem() async throws {
        let a = Mac("Studio")
        let fake = try await Self.store(a)
        let id = Self.linux("box", on: a, chunks: [1])
        let roamingID = try await a.enable("box").roamingID
        let key = Self.pointerKey(roamingID)
        let pointer = try #require(fake.object(at: key))
        let machine = try #require(a.library.machine(id)?.configuration)

        fake.put(Data("{}".utf8), at: key)
        _ = try await a.status()

        let unverified = try #require(await a.roaming.kept(machine))
        #expect(unverified.unverified?.sequence == 1 && unverified.problem != nil)
        fake.delete(at: key)
        _ = try await a.status()
        let gone = try #require(await a.roaming.kept(machine))
        #expect(gone.problem?.problem.description.contains("pointer is gone") == true && gone.unverified == nil)
        fake.put(pointer, at: key)
        _ = try await a.status()
        let read = try #require(await a.roaming.kept(machine))
        #expect(read.problem == nil && read.unverified == nil)
    }

    // A parked copy whose pointer a read found gone is missing in the library too, naming no Mac or checkpoint, until a
    // read finds the pointer again (ADR-0260 points 6 and 12).
    @Test func theKeptStatusOfAParkedCopyIsMissingOnceAReadFindsNoPointer() async throws {
        let (a, b) = (Mac("Studio"), Mac("Air"))
        let fake = try await Self.store(a, b)
        let id = Self.linux("box", on: a, chunks: [1])
        let roamingID = try await a.enable("box").roamingID
        _ = try await a.park("box")
        let key = Self.pointerKey(roamingID)
        let pointer = try #require(fake.object(at: key))
        let machine = try #require(a.library.machine(id)?.configuration)
        #expect(await a.roaming.kept(machine)?.place == .parked)

        fake.delete(at: key)
        let read = try #require(try await a.status().first)

        let gone = try #require(await a.roaming.kept(machine))
        #expect(read.place == .missing && gone == read)
        fake.put(pointer, at: key)
        _ = try await a.status()
        let back = try #require(await a.roaming.kept(machine))
        #expect(back.place == .parked && back.sequence != nil)
    }

    // A read that fails says nothing of where the machine is: a parked copy stays parked in the library, with the
    // pointer this Mac kept and the read's problem (ADR-0260 point 12).
    @Test func theKeptStatusOfAParkedCopyStaysParkedWhenAReadFails() async throws {
        let (a, b) = (Mac("Studio"), Mac("Air"))
        let fake = try await Self.store(a, b)
        let id = Self.linux("box", on: a, chunks: [1])
        let roamingID = try await a.enable("box").roamingID
        _ = try await a.park("box")
        let key = Self.pointerKey(roamingID)
        let machine = try #require(a.library.machine(id)?.configuration)
        let parked = try #require(await a.roaming.kept(machine))

        for method in ["HEAD", "GET"] {
            fake.failNext(Array(repeating: .status(403), count: 4), method: method, at: key)
        }
        let read = try #require(try await a.status().first)

        let kept = try #require(await a.roaming.kept(machine))
        #expect(read.problem != nil && kept.problem == read.problem)
        #expect(kept.place == .parked && kept.sequence == parked.sequence && kept.sequence != nil)
    }

    // This Mac never read a pointer of it that verified: the store's newest checkpoint still names the machine, and
    // nothing says it's free to move, so it moves by force; on the machine's Mac, enabling it again replaces the
    // pointer (ADR-0260 points 6, 11 and 23). One whose pointer the store won't give leaves the others listed.
    @Test func aStatusNamesAMachineWhosePointerItNeverRead() async throws {
        let (a, b) = (Mac("Studio"), Mac("Air"))
        let fake = try await Self.store(a, b)
        Self.linux("box", on: a, chunks: [1])
        Self.linux("web", on: a, chunks: [2])
        let box = try await a.enable("box").roamingID
        let web = try await a.enable("web").roamingID
        await a.roaming.historiesEnded()
        fake.put(Data("{}".utf8), at: Self.pointerKey(box))
        let pointer = Self.pointerKey(web)
        fake.put(try #require(fake.object(at: pointer)), at: pointer, as: .customerKey)

        let statuses = try await b.status()

        let unverified = try #require(statuses.first { $0.roamingID == box })
        #expect(unverified.place == .anotherMac && unverified.mac == nil && unverified.storedName == "box")
        #expect(unverified.unverified?.sequence == 1 && unverified.forced != nil)
        #expect(unverified.problem?.actions == [.moveHere(machine: box, force: true)])
        let mine = try #require(try await a.status().first { $0.roamingID == box })
        #expect(mine.place == .thisMac && mine.problem?.actions == [.roam(machine: "box", store: "home")])
        let refused = try #require(statuses.first { $0.roamingID == web })
        #expect(refused.place == .anotherMac && refused.unverified == nil && refused.forced == nil)
        #expect(refused.problem?.problem.description.contains(RoamingObjectKey.pointer(web)) == true)
    }

    // A first checkpoint that stopped holds the machine's start: osmatesd says so with no read, but while one is under
    // way (ADR-0260 point 12).
    @Test func theKeptStatusSaysAFirstCheckpointStopped() async throws {
        let scene = try await RoamingStandingTests.Scene(.enableThatNeverSentItsPointer)
        let machine = try #require(scene.studio.library.machine(scene.id)?.configuration)
        let stopped = ServiceError.roaming(.enableStopped(store: "home", machine: "box")).explanation

        let kept = try #require(await scene.studio.roaming.kept(machine))
        #expect(kept.place == .enabling && kept.problem == stopped)

        let sent = CountWatch()
        let answer = DispatchSemaphore(value: 0)
        scene.fake.before("PUT", at: RoamingStandingTests.pointerKey) {
            sent.add()
            _ = answer.wait(timeout: .now() + 10)
        }
        let enabling = Task { try await scene.studio.enable("box") }
        #expect(await sent.until { $0 == 1 })
        let during = await scene.studio.roaming.kept(machine)
        answer.signal()
        _ = try await enabling.value
        #expect(during?.place == .enabling && during?.problem == nil)
    }

    enum Standing: CaseIterable {
        case enabling, hereWithNoPointer, hereUnverified, awayUnverified
    }

    enum Unread: CaseIterable {
        case storeUnavailable, storeRefused, pointerUnavailable, pointerRefused

        func fail(_ fake: FakeS3, at pointer: String) {
            let unavailable = Array(repeating: FakeS3.Failure.status(503), count: 4)
            switch self {
            case .storeUnavailable: fake.failNext(unavailable)
            case .storeRefused: fake.failNext([.status(403)])
            case .pointerUnavailable: fake.failNext(unavailable, method: "GET", at: pointer)
            case .pointerRefused: fake.failNext([.status(403)], method: "GET", at: pointer)
            }
        }
    }

    // Whatever keeps osmatesd from the pointer, the machine keeps its next step: Roam Again until its first checkpoint
    // ends, else what the last read found (ADR-0260 point 26).
    @Test(arguments: Standing.allCases, Unread.allCases)
    func aMachineKeepsItsNextStepWhileItsPointerIsUnread(_ standing: Standing, _ unread: Unread) async throws {
        let setup: RoamingStandingTests.Setup =
            switch standing {
            case .enabling: .enableThatNeverSentItsPointer
            case .hereWithNoPointer, .hereUnverified: .here
            case .awayUnverified: .parked
            }
        let scene = try await RoamingStandingTests.Scene(setup)
        let (fake, pointer, mac) = (scene.fake, RoamingStandingTests.pointerKey, scene.studio)
        switch standing {
        case .enabling: break
        case .hereWithNoPointer: fake.delete(at: pointer)
        case .hereUnverified, .awayUnverified: fake.put(Data("{}".utf8), at: pointer)
        }
        let step =
            standing == .awayUnverified
            ? RecoveryAction.moveHere(machine: "box", force: true) : .roam(machine: "box", store: "home")
        let read = try #require(try await mac.status().first?.problem)
        #expect(read.actions == [step])

        unread.fail(fake, at: pointer)
        let problem = try #require(try await mac.status().first?.problem)

        #expect(problem.problem != read.problem && problem.actions == [step], "\(problem)")
        let machine = try #require(mac.library.machine(scene.id)?.configuration)
        #expect(await mac.roaming.kept(machine)?.problem == problem)
    }

    // Once its pointer is there again, made here or put back, a store out of reach has no step.
    @Test(arguments: [true, false]) func aNextStepGoesOnceThePointerIsBack(_ roamsAgain: Bool) async throws {
        let scene = try await RoamingStandingTests.Scene(.here)
        let (fake, key) = (scene.fake, RoamingStandingTests.pointerKey)
        let pointer = try #require(fake.object(at: key))
        fake.delete(at: key)
        #expect(try await scene.studio.status().first?.problem?.actions.count == 1)
        if roamsAgain {
            _ = try await scene.studio.enable("box")
        } else {
            fake.put(pointer, at: key)
            _ = try await scene.studio.checkpoint("box")
        }
        await scene.studio.roaming.historiesEnded()
        let machine = try #require(scene.studio.library.machine(scene.id)?.configuration)
        #expect(await scene.studio.roaming.kept(machine)?.problem == nil)

        Unread.storeUnavailable.fail(fake, at: key)
        let offline = try #require(try await scene.studio.status().first?.problem)

        #expect(offline.actions.isEmpty, "\(offline)")
    }

    @Test func twoMacsRacingAMoveHereLeaveOneWithTheMachine() async throws {
        let a = Mac("Studio")
        let b = Mac("Air")
        let c = Mac("Mini")
        let fake = try await Self.store(a, b, c)
        Self.linux("box", on: a, chunks: [1, 2])
        let roamingID = try await a.enable("box").roamingID
        _ = try await a.park("box")

        async let first = Self.problem { try await b.moveHere(roamingID) }
        async let second = Self.problem { try await c.moveHere(roamingID) }
        let problems = await [first, second]

        #expect(problems.filter { $0 == nil }.count == 1)
        let loser = try #require(problems.compactMap(\.self).first)
        guard case .onAnotherMac(_, _, let mac, _, _, let sequence) = loser else {
            Issue.record("\(loser)")
            return
        }
        let pointer = try Self.pointer(fake, roamingID)
        #expect(sequence == 4 && pointer.mac == mac)
        let contenders = [try b.me, try c.me]
        #expect(contenders.contains(mac))
    }

    @Test func aForcedMoveTakesTheMachineFromASleepingMacWhichFindsItsCopyAFork() async throws {
        let a = Mac("Studio")
        let b = Mac("Air")
        let fake = try await Self.store(a, b)
        let id = Self.linux("box", on: a, chunks: [1, 2])
        let roamingID = try await a.enable("box").roamingID

        let refused = await Self.problem { try await b.moveHere(roamingID) }
        guard case .onAnotherMac(_, _, let mac, let name, _, let sequence) = refused else {
            Issue.record("\(String(describing: refused))")
            return
        }
        let aMac = try a.me
        let bMac = try b.me
        #expect(mac == aMac && name == "Studio" && sequence == 1)
        let stale = await Self.problem {
            try await b.moveHere(roamingID, force: RoamingPointer.Force(mac: mac, sequence: 0))
        }
        guard case .onAnotherMac = stale else {
            Issue.record("\(String(describing: stale))")
            return
        }

        let forced = try await b.moveHere(roamingID, force: RoamingPointer.Force(mac: mac, sequence: sequence))

        #expect(forced.place == .thisMac && forced.sequence == 2)
        #expect(try Self.pointer(fake, roamingID).forcedFrom == RoamingPointer.Force(mac: mac, sequence: 1))
        #expect(b.securityEvents == [.forcedMove])
        a.library.change(id) { $0.disks["disk.img"] = Self.disk([3, 2]) }
        let movedAway = await Self.problem { try await a.checkpoint("box") }
        #expect(movedAway == .movedAway(store: "home", machine: "box", to: "Air"))
        #expect(try await a.status().map(\.place) == [.fork])
        #expect(a.library.machine(id)?.configuration.roaming?.mac == aMac)
        #expect(try Self.pointer(fake, roamingID).mac == bMac)
    }

    // A fork's bundle waits parked while it moves back: a store out of reach midway leaves nothing that starts or
    // checkpoints its old disks (ADR-0260 point 8 step 4).
    @Test func aForkMovingBackStaysParkedUntilItsStateArrives() async throws {
        let a = Mac("Studio")
        let b = Mac("Air")
        let fake = try await Self.store(a, b)
        let id = Self.linux("box", on: a, chunks: [1, 2])
        let roamingID = try await a.enable("box").roamingID
        await a.roaming.historiesEnded()
        _ = try await b.moveHere(roamingID, force: RoamingPointer.Force(mac: try a.me, sequence: 1))
        b.library.change(id) { $0.disks["disk.img"] = Self.disk([3, 2]) }
        _ = try await b.park("box")
        await b.roaming.historiesEnded()
        a.chunks.setAvailable(0)
        fake.failNext(
            Array(repeating: .status(503), count: 4), method: "GET", at: try Self.chunkKey(a, id, fill: 3))

        let unreachable = await Self.problem { try await a.moveHere(roamingID) }

        guard case .storeUnavailable = unreachable else {
            Issue.record("\(String(describing: unreachable))")
            return
        }
        #expect(try Self.pointer(fake, roamingID).mac == (try a.me), "the move goes on when it's asked again")
        let fork = try #require(a.library.machine(id)?.configuration)
        #expect(await Self.problem { try await a.roaming.allowStart(fork) } == .parked(machine: "box"))
        #expect(await Self.problem { try await a.checkpoint("box") } == .parked(machine: "box"))
        #expect(await Self.problem { try await a.enable("box") } == .parked(machine: "box"))
        #expect(try await a.moveHere(roamingID).place == .thisMac)
        #expect(a.library.machine(id)?.disks["disk.img"]?.bytes == Self.disk([3, 2]).bytes)
    }

    @Test func aFirstMoveThatStoppedEndsWithoutItsPointer() async throws {
        let (a, b) = (Mac("Studio"), Mac("Air"))
        let fake = try await Self.store(a, b)
        let id = Self.linux("box", on: a, chunks: [1])
        let roamingID = try await a.enable("box").roamingID
        let chunk = try Self.chunkKey(a, id, fill: 1)
        _ = try await a.park("box")
        await a.roaming.historiesEnded()
        b.chunks.setAvailable(0)
        fake.failNext(Array(repeating: .status(503), count: 4), method: "GET", at: chunk)
        _ = await Self.problem { try await b.moveHere(roamingID) }
        #expect(try Self.pointer(fake, roamingID).mac == (try b.me) && b.library.machine(id) == nil)
        fake.delete(at: Self.pointerKey(roamingID))

        #expect(try await b.moveHere(roamingID).place == .thisMac)

        #expect(b.library.machine(id)?.disks["disk.img"]?.bytes == Self.disk([1]).bytes)
    }

    // ADR-0260 point 12's table: the machines of this Mac that roam through a store with no pointer for them, and the one
    // whose move here stopped before its bundle was made. On the machine's Mac, enabling it again makes the pointer.
    @Test func aStatusListsThisMacsMachinesWithoutAPointer() async throws {
        let (a, b) = (Mac("Studio"), Mac("Air"))
        let fake = try await Self.store(a, b)
        let id = Self.linux("box", on: a, chunks: [1])
        let roamingID = try await a.enable("box").roamingID
        await a.roaming.historiesEnded()
        let chunk = try Self.chunkKey(a, id, fill: 1)
        let pointer = try #require(fake.object(at: Self.pointerKey(roamingID)))
        fake.delete(at: Self.pointerKey(roamingID))

        let here = try #require(try await a.status().first)
        let gone = RoamingProblem.pointerGone(store: "home", machine: "box")
        #expect(
            here.place == .thisMac && here.machine == "box" && here.problem == ServiceError.roaming(gone).explanation)
        #expect(here.problem?.actions == [.roam(machine: "box", store: "home")])
        let machine = try #require(a.library.machine(id)?.configuration)
        #expect(await a.roaming.kept(machine)?.problem == here.problem)
        #expect(await Self.problem { try await a.checkpoint("box") } == gone)
        #expect(try await b.status().isEmpty)

        fake.put(pointer, at: Self.pointerKey(roamingID))
        #expect(try await a.status().first?.problem == nil)
        _ = try await a.park("box")
        b.chunks.setAvailable(0)
        fake.failNext(Array(repeating: .status(503), count: 4), method: "GET", at: chunk)
        _ = await Self.problem { try await b.moveHere(roamingID) }
        fake.delete(at: Self.pointerKey(roamingID))

        let stopped = try #require(try await b.status().first)
        #expect(stopped.place == .moving && stopped.storedName == "box" && stopped.problem == nil)
        let parked = try #require(try await a.status().first)
        #expect(parked.place == .missing && parked.problem == nil)
        #expect(try await b.moveHere("box").place == .thisMac)
    }

    enum LostPointer: CaseIterable {
        case deleted, putOver, putBack
    }

    // Someone with the store's credential deletes the pointer, puts something over it or puts an older one back, while a
    // move here waits to go on: enabling roaming never sends the old disks, and the move still ends. They may have
    // deleted more, or a `roam disable` that stopped did: the next checkpoint sends it again (ADR-0260 points 6 and 8).
    @Test(arguments: LostPointer.allCases) func aMoveThatStoppedEndsWithoutItsPointer(_ lost: LostPointer) async throws
    {
        let (a, b) = (Mac("Studio"), Mac("Air"))
        let fake = try await Self.store(a, b)
        let id = Self.linux("box", on: a, chunks: [1, 2])
        let roamingID = try await a.enable("box").roamingID
        _ = try await a.park("box")
        await a.roaming.historiesEnded()
        _ = try await b.moveHere(roamingID)
        let older = try #require(fake.object(at: Self.pointerKey(roamingID)))
        b.library.change(id) { $0.disks["disk.img"] = Self.disk([3, 2]) }
        let changed = try Self.chunkKey(b, id, fill: 3)
        let same = try Self.chunkKey(b, id, fill: 2)
        _ = try await b.park("box")
        await b.roaming.historiesEnded()
        a.chunks.setAvailable(0)
        fake.failNext(Array(repeating: .status(503), count: 4), method: "GET", at: changed)
        _ = await Self.problem { try await a.moveHere(roamingID) }
        let mine = try Self.pointer(fake, roamingID)
        #expect(mine.mac == (try a.me))
        switch lost {
        case .deleted: fake.delete(at: Self.pointerKey(roamingID))
        case .putOver: fake.put(Data("{}".utf8), at: Self.pointerKey(roamingID))
        case .putBack: fake.put(older, at: Self.pointerKey(roamingID))
        }
        if lost != .putOver { fake.delete(at: same) }

        let enabled = await Self.problem { try await a.enable("box") }
        if lost != .putOver {
            #expect(enabled == .parked(machine: "box"))
            let status = try #require(try await a.status().first)
            #expect(status.place == .moving && status.problem == nil)
        } else {
            for refused in [enabled, await Self.problem { try await a.moveHere("box") }] {
                guard case .objectUnverified = refused else {
                    Issue.record("\(String(describing: refused))")
                    return
                }
            }
        }
        let force = lost == .putOver ? RoamingPointer.Force(mac: mine.mac ?? "", sequence: mine.sequence) : nil
        #expect(try await a.moveHere(roamingID, force: force).place == .thisMac)

        #expect(a.library.machine(id)?.disks["disk.img"]?.bytes == Self.disk([3, 2]).bytes)
        #expect(try Self.pointer(fake, roamingID).sequence > mine.sequence)
        _ = try await a.checkpoint("box")
        #expect(fake.object(at: same) != nil)
        _ = try await a.park("box")
        #expect(try await b.moveHere(roamingID).place == .thisMac)
    }

    // Air's record of the store is new, and the pointer put back is one that Air wrote: the checkpoints above it tell,
    // and one more that Air sent is the newest (ADR-0260 point 6).
    @Test(arguments: [1, 2], [LostPointer.putBack, .deleted])
    func aMoveOverThisMacsOwnOlderPointerReadsTheCheckpoints(_ missed: Int, _ lost: LostPointer) async throws {
        let (a, b) = (Mac("Studio"), Mac("Air"))
        let fake = FakeS3()
        let secret = try await RoamingTests.made(fake, by: a)
        try await RoamingTests.joined(b, fake, approvedBy: a)
        let id = Self.linux("box", on: a, chunks: [1])
        let roamingID = try await a.enable("box").roamingID
        _ = try await a.park("box")
        _ = try await b.moveHere(roamingID)
        let older = try #require(fake.object(at: Self.pointerKey(roamingID)))
        for fill in 1...missed {
            b.library.change(id) { $0.disks["disk.img"] = Self.disk([UInt8(fill + 1)]) }
            if fill < missed { _ = try await b.checkpoint("box") }
        }
        _ = try await b.park("box")
        await b.roaming.historiesEnded()
        _ = try await b.roaming.roaming(.removeStore("home"))
        fake.put(older, at: Self.pointerKey(roamingID))
        _ = try await b.join(fake, recoveryKey: secret)
        if lost == .deleted {
            #expect(try await b.status().first?.place == .moving)
            fake.delete(at: Self.pointerKey(roamingID))
        }

        let refused = await Self.problem { try await b.moveHere(roamingID) }

        if missed == 1 {
            #expect(refused == nil)
            #expect(b.library.machine(id)?.disks["disk.img"]?.bytes == Self.disk([2]).bytes)
        } else {
            guard case .rollbackRefused = refused else {
                Issue.record("\(String(describing: refused))")
                return
            }
        }
    }

    @Test func aForcedMoveTakesTheCheckpointWhosePointerNeverLanded() async throws {
        let a = Mac("Studio")
        let b = Mac("Air")
        let fake = try await Self.store(a, b)
        let id = Self.linux("box", on: a, chunks: [1, 2])
        let roamingID = try await a.enable("box").roamingID
        await a.roaming.historiesEnded()
        a.library.change(id) { $0.disks["disk.img"] = Self.disk([3, 2]) }
        fake.failNext(
            Array(repeating: .lostAnswer(committed: false), count: 4), method: "PUT", at: Self.pointerKey(roamingID))
        let unresolved = await Self.problem { try await a.checkpoint("box") }
        #expect(unresolved == .writeUnresolved(store: "home", machine: "box"))

        _ = try await b.moveHere(roamingID, force: RoamingPointer.Force(mac: try a.me, sequence: 1))

        #expect(b.library.machine(id)?.disks["disk.img"]?.bytes == Self.disk([3, 2]).bytes)
        #expect(b.library.machine(id)?.snapshots == [.received(sequence: 2)])
    }

    // A manifest names the first release of its format, not its build: a patch behind takes it.
    @Test func aCheckpointOfANewerBuildMovesToOneOfItsFormat() async throws {
        let a = Mac("Studio", version: "0.8.2")
        let b = Mac("Air", version: "0.8.0-beta.1")
        _ = try await Self.store(a, b)
        Self.linux("box", on: a, chunks: [1])
        let roamingID = try await a.enable("box").roamingID
        _ = try await a.park("box")

        #expect(try await b.moveHere(roamingID).place == .thisMac)
    }

    @Test func aManifestTooNewIsRefusedBeforeThePointerNamesThisMac() async throws {
        let a = Mac("Studio")
        let b = Mac("Air", version: "0.7.9")
        let fake = try await Self.store(a, b)
        Self.linux("box", on: a, chunks: [1])
        let roamingID = try await a.enable("box").roamingID
        _ = try await a.park("box")

        let refused = await Self.problem { try await b.moveHere(roamingID) }

        #expect(
            refused
                == .manifestTooNew(
                    store: "home", machine: roamingID, oldestReader: RoamingManifest.oldestFormatReader))
        let pointer = try Self.pointer(fake, roamingID)
        #expect(pointer.mac == nil && pointer.sequence == 3)
        #expect(b.library.machines.isEmpty)
    }

    @Test func aMoveThatCantWriteHereParksThePointerAgain() async throws {
        let a = Mac("Studio")
        let b = Mac("Air")
        let fake = try await Self.store(a, b)
        Self.linux("box", on: a, chunks: [1, 2])
        let roamingID = try await a.enable("box").roamingID
        _ = try await a.park("box")
        b.library.failReceive(afterWrites: 1)

        _ = await Self.problem { try await b.moveHere(roamingID) }

        #expect(try Self.pointer(fake, roamingID).mac == nil)
        #expect(try await b.status().map(\.place) == [.parked])
    }

    // Short of room for a prefetch, the move meets the gap only once the pointer names it.
    @Test func aMoveThatMissesAChunkParksThePointerAgain() async throws {
        let a = Mac("Studio")
        let b = Mac("Air")
        let fake = try await Self.store(a, b)
        Self.linux("box", on: a, chunks: [1, 2])
        let roamingID = try await a.enable("box").roamingID
        _ = try await a.park("box")
        fake.delete(at: try #require(Self.objects(fake, "chunks").first))
        b.chunks.setAvailable(0)

        let refused = await Self.problem { try await b.moveHere(roamingID) }

        guard case .storeDamaged = refused else {
            Issue.record("\(String(describing: refused))")
            return
        }
        #expect(try Self.pointer(fake, roamingID).mac == nil)
    }

    // The Mac that made the checkpoint still has the chunk the store lost: moved back there, the machine's next
    // checkpoint heads every object and creates the chunk again (ADR-0260 point 8).
    @Test func aMoveBackAfterAMoveThatMissedAChunkCreatesItAgain() async throws {
        let a = Mac("Studio")
        let b = Mac("Air")
        let fake = try await Self.store(a, b)
        let id = Self.linux("box", on: a, chunks: [1, 2])
        let roamingID = try await a.enable("box").roamingID
        let gone = try Self.chunkKey(a, id, fill: 2)
        _ = try await a.park("box")
        fake.delete(at: gone)
        b.chunks.setAvailable(0)
        let refused = await Self.problem { try await b.moveHere(roamingID) }
        guard case .storeDamaged = refused else {
            Issue.record("\(String(describing: refused))")
            return
        }

        _ = try await a.moveHere(roamingID)
        _ = try await a.park("box")

        #expect(fake.object(at: gone) != nil)
        _ = try await b.moveHere(roamingID)
        #expect(b.library.machine(id)?.disks["disk.img"]?.bytes == Self.disk([1, 2]).bytes)
    }

    // The answer to the pointer parked again never came: asked again, the move starts over.
    @Test func aMoveWhoseParkHadNoAnswerStartsOver() async throws {
        let (a, b) = (Mac("Studio"), Mac("Air"))
        let fake = try await Self.store(a, b)
        let id = Self.linux("box", on: a, chunks: [1, 2])
        let roamingID = try await a.enable("box").roamingID
        let key = try Self.chunkKey(a, id, fill: 2)
        let chunk = try #require(fake.object(at: key))
        _ = try await a.park("box")
        fake.delete(at: key)
        b.chunks.setAvailable(0)
        fake.before("GET", at: key) {
            fake.failNext(
                Array(repeating: .lostAnswer(committed: true), count: 4), method: "PUT", at: Self.pointerKey(roamingID))
        }
        _ = await Self.problem { try await b.moveHere(roamingID) }
        #expect(try Self.pointer(fake, roamingID).mac == nil && b.record(roamingID)?.pointer?.mac == (try b.me))
        fake.put(chunk, at: key)

        #expect(try await b.moveHere(roamingID).place == .thisMac)
    }

    // MARK: - Prefetch

    static func chunkGETs(_ fake: FakeS3, after count: Int) -> Int {
        fake.requests.dropFirst(count).filter { $0.method == "GET" && $0.path.contains("/chunks/") }.count
    }

    @Test func aPrefetchWhileAnotherMacHasTheMachineLeavesItsMoveNoChunkToFetch() async throws {
        let a = Mac("Studio")
        let b = Mac("Air")
        let fake = try await Self.store(a, b)
        let id = Self.linux("box", on: a, chunks: [1, nil, 0, 2, 1])
        let roamingID = try await a.enable("box").roamingID

        let prefetched = try await b.prefetch("box")

        #expect(prefetched.place == .anotherMac && prefetched.prefetched != nil)
        #expect(b.chunks.objects(of: roamingID).count == 2, "a hole and a chunk of zeros aren't fetched")
        let pointer = try Self.pointer(fake, roamingID)
        #expect(pointer.mac == (try a.me) && pointer.sequence == 1, "a prefetch writes nothing")

        _ = try await a.park("box")
        let before = fake.requests.count
        let moved = try await b.moveHere(roamingID)

        #expect(moved.place == .thisMac && moved.prefetched == nil)
        #expect(Self.chunkGETs(fake, after: before) == 0)
        #expect(b.library.machine(id)?.disks["disk.img"]?.bytes == a.library.machine(id)?.disks["disk.img"]?.bytes)
        #expect(b.chunks.objects(of: roamingID).isEmpty)
    }

    // A fork's bundle names this Mac, and its prefetch fetches what moving back takes (ADR-0260 point 8).
    @Test func aForkPrefetchesTheCheckpointItWouldMoveBackTo() async throws {
        let a = Mac("Studio")
        let b = Mac("Air")
        let fake = try await Self.store(a, b)
        let id = Self.linux("box", on: a, chunks: [1])
        let roamingID = try await a.enable("box").roamingID
        await a.roaming.historiesEnded()
        _ = try await b.moveHere(roamingID, force: RoamingPointer.Force(mac: try a.me, sequence: 1))
        await b.roaming.historiesEnded()
        b.library.change(id) { $0.disks["disk.img"] = Self.disk([2]) }
        _ = try await b.checkpoint("box")
        _ = await Self.problem { try await a.checkpoint("box") }

        let prefetched = try await a.prefetch("box")

        #expect(prefetched.place == .fork && prefetched.prefetched != nil)
        #expect(a.chunks.objects(of: roamingID).count == 1)
        #expect(try Self.pointer(fake, roamingID).mac == (try b.me), "a prefetch writes nothing")
    }

    // Only what differs from the checkpoint this Mac last had, and only the newest checkpoint's.
    @Test func aPrefetchTakesWhatThisMacsCopyLacks() async throws {
        let a = Mac("Studio")
        let b = Mac("Air")
        _ = try await Self.store(a, b)
        let id = Self.linux("box", on: a, chunks: [1, 2, 3])
        let roamingID = try await a.enable("box").roamingID
        _ = try await a.park("box")
        _ = try await b.moveHere(roamingID)
        _ = try await b.park("box")
        _ = try await a.moveHere(roamingID)
        a.library.change(id) { $0.disks["disk.img"] = Self.disk([4, 2, 3]) }
        try await a.library.noteRun(id)
        _ = try await a.checkpoint("box")

        _ = try await b.prefetch("box")

        #expect(Set(b.chunks.objects(of: roamingID).keys) == [try Self.chunkID(a, id, fill: 4)])

        a.library.change(id) { $0.disks["disk.img"] = Self.disk([5, 2, 3]) }
        try await a.library.noteRun(id)
        _ = try await a.checkpoint("box")
        _ = try await b.prefetch("box")

        #expect(Set(b.chunks.objects(of: roamingID).keys) == [try Self.chunkID(a, id, fill: 5)])
    }

    @Test func aPrefetchedChunkThatDoesntOpenIsReadFromTheStore() async throws {
        let a = Mac("Studio")
        let b = Mac("Air")
        let fake = try await Self.store(a, b)
        let id = Self.linux("box", on: a, chunks: [1, 2])
        let roamingID = try await a.enable("box").roamingID
        _ = try await b.prefetch(roamingID)
        b.chunks.replace(try Self.chunkID(a, id, fill: 1), of: roamingID, with: Data("not a chunk".utf8))
        _ = try await a.park("box")
        let before = fake.requests.count

        _ = try await b.moveHere(roamingID)

        #expect(Self.chunkGETs(fake, after: before) == 1)
        #expect(b.library.machine(id)?.disks["disk.img"]?.bytes == a.library.machine(id)?.disks["disk.img"]?.bytes)
    }

    @Test func aMoveThatMissesAChunkRefusesBeforeThePointerNamesThisMac() async throws {
        let a = Mac("Studio")
        let b = Mac("Air")
        let fake = try await Self.store(a, b)
        Self.linux("box", on: a, chunks: [1, 2])
        let roamingID = try await a.enable("box").roamingID
        let parked = try await a.park("box")
        fake.delete(at: try #require(Self.objects(fake, "chunks").first))

        let refused = await Self.problem { try await b.moveHere(roamingID) }

        guard case .storeDamaged = refused else {
            Issue.record("\(String(describing: refused))")
            return
        }
        let pointer = try Self.pointer(fake, roamingID)
        #expect(pointer.mac == nil && pointer.sequence == parked.sequence)
    }

    @Test func aPrefetchShortOfRoomIsRefused() async throws {
        let a = Mac("Studio")
        let b = Mac("Air")
        _ = try await Self.store(a, b)
        Self.linux("box", on: a, chunks: [1, 2])
        let roamingID = try await a.enable("box").roamingID
        b.chunks.setAvailable(1000)

        let error = await #expect(throws: ServiceError.self) { try await b.prefetch(roamingID) }

        guard case .insufficientSpace(_, let available, _, .prefetch)? = error else {
            Issue.record("\(String(describing: error))")
            return
        }
        #expect(available == 1000 && b.chunks.objects(of: roamingID).isEmpty)
    }

    // MARK: - Lost answers

    @Test func aPointerWriteWhoseAnswerWasLostIsFoundByItsWriteID() async throws {
        let a = Mac("Studio")
        let fake = try await Self.store(a)
        Self.linux("box", on: a, chunks: [1])
        let roamingID = try await a.enable("box").roamingID
        fake.failNext([.lostAnswerCommittingLater], method: "PUT", at: Self.pointerKey(roamingID))

        let saved = try await a.checkpoint("box")

        #expect(saved.sequence == 2 && a.record(roamingID)?.unresolved == [])
    }

    @Test func anUnresolvedPointerWriteIsSentAgainBeforeTheNext() async throws {
        let a = Mac("Studio")
        let fake = try await Self.store(a)
        Self.linux("box", on: a, chunks: [1])
        let roamingID = try await a.enable("box").roamingID
        await a.roaming.historiesEnded()
        fake.failNext(
            Array(repeating: .lostAnswer(committed: false), count: 4), method: "PUT", at: Self.pointerKey(roamingID))

        let unresolved = await Self.problem { try await a.checkpoint("box") }
        #expect(unresolved == .writeUnresolved(store: "home", machine: "box"))
        #expect(a.record(roamingID)?.unresolved.count == 1 && a.library.openCheckpoints == 0)

        let saved = try await a.checkpoint("box")

        #expect(saved.sequence == 3 && a.record(roamingID)?.unresolved == [])
        #expect(try Self.pointer(fake, roamingID).sequence == 3)
    }

    // A refusal after an attempt whose answer was lost leaves the write unresolved, since the store may have taken it:
    // a start the store can't be asked about waits (ADR-0260 points 6 and 12).
    @Test func aParkRefusedAfterALostAnswerStaysUnresolved() async throws {
        let a = Mac("Studio")
        let fake = try await Self.store(a)
        let id = Self.linux("box", on: a, chunks: [1])
        let roamingID = try await a.enable("box").roamingID
        await a.roaming.historiesEnded()
        let key = Self.pointerKey(roamingID)
        // The park's last checkpoint lands; its own write is the second.
        fake.before("PUT", at: key) {
            fake.before("PUT", at: key) {
                fake.failNext([.lostAnswer(committed: true), .status(403)], method: "PUT", at: key)
            }
        }

        let refused = await Self.problem { try await a.park("box") }

        guard case .storeRefused(_, 403, _, _, _, _) = refused else {
            Issue.record("\(String(describing: refused))")
            return
        }

        #expect(a.record(roamingID)?.unresolved.first?.kind == .park)
        fake.failNext(Array(repeating: .status(503), count: 4), method: "GET", at: key)
        let configuration = try #require(a.library.machine(id)?.configuration)
        let start = await Self.problem { try await a.roaming.allowStart(configuration) }
        #expect(start == .writeUnresolved(store: "home", machine: "box"))
        let kept = await a.roaming.kept(configuration)
        #expect(kept?.problem == ServiceError.roaming(.writeUnresolved(store: "home", machine: "box")).explanation)
    }

    // A write whose request is still under way has its answer to come, and the listing says no problem.
    @Test func aWriteUnderWayIsntUnresolved() async throws {
        let a = Mac("Studio")
        let fake = try await Self.store(a)
        let id = Self.linux("box", on: a, chunks: [1])
        let roamingID = try await a.enable("box").roamingID
        await a.roaming.historiesEnded()
        let configuration = try #require(a.library.machine(id)?.configuration)
        let sent = CountWatch()
        let answer = DispatchSemaphore(value: 0)
        fake.before("PUT", at: Self.pointerKey(roamingID)) {
            sent.add()
            _ = answer.wait(timeout: .now() + 10)
        }

        let checkpoint = Task { try await a.checkpoint("box") }
        #expect(await sent.until { $0 == 1 })
        let writing = await a.roaming.kept(configuration)
        answer.signal()
        _ = try await checkpoint.value

        #expect(a.record(roamingID)?.unresolved.isEmpty == true)
        #expect(writing != nil && writing?.problem == nil)
    }

    // Deleted while the machine's Mac writes it: a park's own write follows its last checkpoint's (ADR-0260 point 6).
    @Test(arguments: [RoamingPointerWrite.Kind.checkpoint, .park, .enable])
    func aPointerDeletedDuringAWriteIsGoneAndEnableMakesItAgainAboveTheHighest(_ kind: RoamingPointerWrite.Kind)
        async throws
    {
        let a = Mac("Studio")
        let fake = try await Self.store(a)
        Self.linux("box", on: a, chunks: [1])
        let roamingID = try await a.enable("box").roamingID
        _ = try await a.checkpoint("box")
        await a.roaming.historiesEnded()
        let key = Self.pointerKey(roamingID)
        if kind == .park { fake.before("PUT", at: key) {} }
        if kind == .enable { fake.put(Data("{}".utf8), at: key) }
        fake.before("PUT", at: key) { fake.delete(at: key) }

        let gone = await Self.problem {
            switch kind {
            case .park: try await a.park("box")
            case .enable: try await a.enable("box")
            default: try await a.checkpoint("box")
            }
        }

        #expect(gone == .pointerGone(store: "home", machine: "box"))
        #expect(gone?.explanation.actions == [.roam(machine: "box", store: "home")])
        let again = try await a.enable("box")
        #expect(again.place == .thisMac && again.sequence == (kind == .park ? 4 : 3))
    }

    // Deleted, or with something that isn't one in its place. Whoever did it, or a disable that stopped, may have
    // deleted more of the machine.
    @Test(arguments: [nil, Data("{}".utf8)]) func anEnableOverALostPointerSendsWhatWentWithIt(_ found: Data?)
        async throws
    {
        let (a, b) = (Mac("Studio"), Mac("Air"))
        let fake = try await Self.store(a, b)
        let id = Self.linux("box", on: a, chunks: [1, 2])
        let roamingID = try await a.enable("box").roamingID
        await a.roaming.historiesEnded()
        for folder in ["chunks", "files"] {
            fake.delete(at: try #require(Self.objects(fake, folder).first))
        }
        if let found {
            fake.put(found, at: Self.pointerKey(roamingID))
        } else {
            fake.delete(at: Self.pointerKey(roamingID))
        }
        a.library.change(id) { $0.disks["disk.img"] = Self.disk([1, 2, 3]) }

        #expect(try await a.enable("box").sequence == 2)
        _ = try await a.park("box")

        #expect(try await b.moveHere(roamingID).place == .thisMac)
        #expect(b.library.machine(id)?.disks["disk.img"]?.bytes == Self.disk([1, 2, 3]).bytes)
    }

    // No Mac has a parked machine, so none enables it again.
    @Test func aParkedMachineWhosePointerDoesntVerifyMovesByForce() async throws {
        let (a, b) = (Mac("Studio"), Mac("Air"))
        let fake = try await Self.store(a, b)
        Self.linux("box", on: a, chunks: [1])
        let roamingID = try await a.enable("box").roamingID
        _ = try await a.park("box")
        #expect(try await b.status().first?.forced == nil)
        fake.put(Data("{}".utf8), at: Self.pointerKey(roamingID))

        for refused in [
            await Self.problem { try await a.enable("box") }, await Self.problem { try await b.moveHere(roamingID) },
        ] {
            guard case .objectUnverified(_, RoamingObjectKey.pointer(roamingID), _) = refused else {
                Issue.record("\(String(describing: refused))")
                return
            }
        }
        let status = try #require(try await b.status().first)
        #expect(status.forced == RoamingPointer.Force(mac: "", sequence: 0))
        #expect(status.unverified?.sequence == 2)
        #expect(
            status.forcedQuestion(of: "box")?.hasPrefix(
                "Someone may have changed which Mac has box: its pointer in home doesn't verify. This Mac takes "
                    + "its newest checkpoint that does, 2 of ") == true)
        #expect(try await b.moveHere(roamingID, force: try #require(status.forced)).place == .thisMac)
    }

    // A forced move over an unverified pointer takes the newest checkpoint and not the one this Mac kept. One whose
    // pointer verifies, or that a problem stops, is asked about as what it is.
    @Test func theQuestionOfAForcedMoveSaysWhatTheMoveTakes() async throws {
        let (a, b) = (Mac("Studio"), Mac("Air"))
        let fake = try await Self.store(a, b)
        Self.linux("box", on: a, chunks: [1])
        let roamingID = try await a.enable("box").roamingID
        let older = try #require(fake.object(at: Self.pointerKey(roamingID)))
        let on = try #require(try await b.status().first)
        #expect(on.forced == RoamingPointer.Force(mac: try a.me, sequence: 1))
        #expect(
            on.forcedQuestion(of: "box")?.hasPrefix("box is on Studio. This Mac takes it as of checkpoint 1 of ")
                == true)
        _ = try await a.checkpoint("box")

        let pointer = try #require(fake.object(at: Self.pointerKey(roamingID)))
        fake.put(Data("{}".utf8), at: Self.pointerKey(roamingID))
        let unverified = try #require(try await b.status().first)
        #expect(unverified.sequence == 1 && unverified.unverified?.sequence == 2)
        #expect(unverified.forcedQuestion(of: "box")?.contains("its newest checkpoint that does, 2 of ") == true)
        let here = try #require(try await a.status().first)
        #expect(here.forcedQuestion(of: "box")?.contains("what box did here since is lost. Enabling") == true)

        fake.put(pointer, at: Self.pointerKey(roamingID))
        #expect(try await b.status().first?.forced?.sequence == 2)
        #expect(try await a.status().first?.forced == nil)
        fake.put(older, at: Self.pointerKey(roamingID))
        let rolledBack = try #require(try await b.status().first)
        #expect(String(describing: rolledBack.problem).contains("put back an older pointer"))
        #expect(rolledBack.forced == nil && rolledBack.forcedQuestion(of: "box") == nil)
    }

    // Air never read the pointer that was there, whose sequence its record of the machine lacks. Studio and Mini, which
    // did, take Air's for the machine's newest and not for one put back.
    @Test func aForcedMoveOverAPointerThatDoesntVerifyPassesEveryWriteOfIt() async throws {
        let (a, b, c) = (Mac("Studio"), Mac("Air"), Mac("Mini"))
        let fake = try await Self.store(a, b, c)
        let id = Self.linux("box", on: a, chunks: [1])
        let roamingID = try await a.enable("box").roamingID
        for fill in UInt8(2)...5 {
            a.library.change(id) { $0.disks["disk.img"] = Self.disk([fill]) }
            _ = try await a.checkpoint("box")
        }
        await a.roaming.historiesEnded()
        _ = await Self.problem { try await c.moveHere(roamingID) }
        fake.put(Data("{}".utf8), at: Self.pointerKey(roamingID))

        _ = try await b.moveHere(roamingID, force: RoamingPointer.Force(mac: try a.me, sequence: 1))
        b.clock.advance(by: .seconds(121))

        let refused = await Self.problem { try await a.checkpoint("box") }
        #expect(refused == .movedAway(store: "home", machine: "box", to: "Air"))
        _ = try await b.park("box")
        #expect(try await c.moveHere(roamingID).place == .thisMac)
        #expect(c.library.machine(id)?.disks["disk.img"]?.bytes == Self.disk([5]).bytes)
    }

    // A copy of the bundle that a restore brought to another Mac stays parked (ADR-0260 point 6).
    @Test func aCopyOfTheBundleDoesntMakeALostPointerAgain() async throws {
        let a = Mac("Studio")
        let b = Mac("Air")
        let fake = try await Self.store(a, b)
        let id = Self.linux("box", on: a, chunks: [1])
        let roamingID = try await a.enable("box").roamingID
        await a.roaming.historiesEnded()
        b.library.add(try #require(a.library.machine(id)))
        fake.delete(at: Self.pointerKey(roamingID))

        let refused = await Self.problem { try await b.enable("box") }

        #expect(refused == .parked(machine: "box"))
        #expect(fake.object(at: Self.pointerKey(roamingID)) == nil)
    }

    // A fork whose bundle still names it learned of the forced move: a pointer gone since is the store's damage. Its
    // enable makes no pointer, and its disable deletes nothing of the machine the other Mac runs (ADR-0260 point 6).
    @Test func aForkNeitherMakesALostPointerAgainNorDeletesTheMachine() async throws {
        let a = Mac("Studio")
        let b = Mac("Air")
        let fake = try await Self.store(a, b)
        let id = Self.linux("box", on: a, chunks: [1])
        let roamingID = try await a.enable("box").roamingID
        await a.roaming.historiesEnded()
        _ = try await b.moveHere(roamingID, force: RoamingPointer.Force(mac: try a.me, sequence: 1))
        await b.roaming.historiesEnded()
        let movedAway = RoamingProblem.movedAway(store: "home", machine: "box", to: "Air")
        #expect(await Self.problem { try await a.checkpoint("box") } == movedAway)
        let kept = fake.keys.filter { $0.contains("/machines/\(roamingID)/") && !$0.hasSuffix("/pointer.json") }
        fake.delete(at: Self.pointerKey(roamingID))

        #expect(await Self.problem { try await a.enable("box") } == .parked(machine: "box"))
        let disabling = await Self.problem { try await a.machine(.disable(machine: "box", local: false)) }
        #expect(disabling == .parked(machine: "box"))

        #expect(fake.object(at: Self.pointerKey(roamingID)) == nil)
        #expect(fake.keys.filter { $0.contains("/machines/\(roamingID)/") } == kept)
        #expect(a.library.machine(id)?.configuration.roaming != nil)
    }

    // A fork that read nothing since the forced move still keeps its own write as the newest pointer. Once the pointer
    // is gone, the other Mac's checkpoint above it says the machine went on there: the fork's enable makes no pointer,
    // its disable deletes nothing of the machine the other Mac runs, and both name that Mac. That Mac's own enable
    // makes the pointer again, whatever older checkpoint of this one is there: the fork learns of it, and once that
    // Mac parks it, moves it here (ADR-0260 point 6).
    @Test func aForkThatMissedTheForcedMoveNeitherMakesALostPointerAgainNorDeletesTheMachine() async throws {
        let a = Mac("Studio")
        let b = Mac("Air")
        let (fake, id, roamingID) = try await Self.missedForcedMove(a, b)
        let kept = fake.keys.filter { $0.contains("/machines/\(roamingID)/") && !$0.hasSuffix("/pointer.json") }
        fake.delete(at: Self.pointerKey(roamingID))
        #expect(a.record(roamingID)?.pointer?.mac == (try a.me), "this Mac read nothing since its own write")

        // What a roster change saves while the enable reads the manifests stays.
        let records = a.records
        let device = try a.me
        fake.before("GET", at: Self.pointerKey(roamingID)) {
            var stores = (try? records.stores(device: device)) ?? []
            stores[0].noted.insert("saved meanwhile")
            try? records.save(stores, device: device)
        }

        let lost = RoamingProblem.pointerLost(store: "home", machine: "box", mac: "Air", sequence: 3)
        #expect(await Self.problem { try await a.enable("box") } == lost)
        #expect(a.records.all.first?.noted.contains("saved meanwhile") == true)
        let disabling = await Self.problem { try await a.machine(.disable(machine: "box", local: false)) }
        #expect(disabling == lost)
        #expect(ServiceError.roaming(lost).explanation.actions == [.delete(name: "box")])

        #expect(Set(a.securityEvents) == [.pointerMissing])
        #expect(fake.object(at: Self.pointerKey(roamingID)) == nil)
        #expect(fake.keys.filter { $0.contains("/machines/\(roamingID)/") } == kept)
        #expect(a.library.machine(id)?.configuration.roaming != nil)
        #expect(try await b.enable("box").sequence == 4)
        let movedAway = RoamingProblem.movedAway(store: "home", machine: "box", to: "Air")
        #expect(await Self.problem { try await a.enable("box") } == movedAway)
        await b.roaming.historiesEnded()
        _ = try await b.park("box")
        #expect(try await a.moveHere(roamingID).place == .thisMac)
    }

    // The Mac that took the machine from this one was removed since: its checkpoint stays verified, but no Mac can make
    // the pointer again, so the copy here names no Mac and offers only deleting or cloning it (ADR-0260 point 6).
    @Test func aLostPointerWhoseNewestCheckpointARemovedMacTookNamesNoMac() async throws {
        let a = Mac("Studio")
        let b = Mac("Air")
        let (fake, _, roamingID) = try await Self.missedForcedMove(a, b)
        _ = try await a.remove(b)
        fake.delete(at: Self.pointerKey(roamingID))

        let lost = RoamingProblem.pointerLost(store: "home", machine: "box", mac: nil, sequence: 3)
        #expect(await Self.problem { try await a.enable("box") } == lost)
        let explanation = ServiceError.roaming(lost).explanation
        #expect(explanation.actions == [.delete(name: "box")])
        #expect(explanation.suggestion?.contains("on that Mac") == false)
    }

    // A checkpoint above this Mac's that it can't open and verify counts for nothing once the pointer is gone: anyone
    // with the store's credential can put such an object there, or take away the key protectors that open one. The
    // machine's Mac makes the pointer again, and the Mac that took the machine answers it as a rollback (ADR-0260
    // point 6).
    @Test func aCheckpointThisMacCantVerifyDoesntStopItsEnable() async throws {
        let a = Mac("Studio")
        let b = Mac("Air")
        let (fake, _, roamingID) = try await Self.missedForcedMove(a, b)
        fake.delete(at: Self.pointerKey(roamingID))
        for key in fake.keys where key.contains("/machines/\(roamingID)/keys/") {
            fake.delete(at: key)
        }

        let enabled = try await a.enable("box")

        #expect(enabled.place == .thisMac && enabled.sequence == 2)
        #expect(try Self.pointer(fake, roamingID).mac == (try a.me))
        #expect(a.securityEvents.isEmpty)
    }

    // `b` took the machine from `a` with a forced move and sent checkpoint 3, which `a`, off meanwhile, never read.
    static func missedForcedMove(_ a: Mac, _ b: Mac) async throws -> (FakeS3, VirtualMachineID, String) {
        let fake = try await Self.store(a, b)
        let id = Self.linux("box", on: a, chunks: [1])
        let roamingID = try await a.enable("box").roamingID
        await a.roaming.historiesEnded()
        _ = try await b.moveHere(roamingID, force: RoamingPointer.Force(mac: try a.me, sequence: 1))
        b.library.change(id) { $0.disks["disk.img"] = Self.disk([2]) }
        b.clock.advance(by: .seconds(121))
        #expect(try await b.checkpoint("box").sequence == 3)
        await b.roaming.historiesEnded()
        return (fake, id, roamingID)
    }

    // Without the pointer, nothing tells the machine's Mac that the store's objects are its machine's alone: its
    // disable deletes none of them and offers to enable the machine again, and goes on once that enable made the
    // pointer again (ADR-0260 point 6).
    @Test func aDisableWithoutThePointerDeletesNothing() async throws {
        let a = Mac("Studio")
        let fake = try await Self.store(a)
        let id = Self.linux("box", on: a, chunks: [1])
        let roamingID = try await a.enable("box").roamingID
        await a.roaming.historiesEnded()
        let kept = fake.keys.filter { $0.contains("/machines/\(roamingID)/") && !$0.hasSuffix("/pointer.json") }
        fake.delete(at: Self.pointerKey(roamingID))

        let refused = await Self.problem { try await a.machine(.disable(machine: "box", local: false)) }

        #expect(refused == .pointerGone(store: "home", machine: "box"))
        #expect(refused?.explanation.actions == [.roam(machine: "box", store: "home")])
        #expect(fake.keys.filter { $0.contains("/machines/\(roamingID)/") } == kept)
        _ = try await a.enable("box")
        await a.roaming.historiesEnded()
        _ = try await a.machine(.disable(machine: "box", local: false))
        #expect(fake.keys.filter { $0.contains(roamingID) }.isEmpty)
        #expect(a.library.machine(id)?.configuration.roaming == nil)
    }

    // A store out of reach can still be left: on the machine's Mac the machine stops roaming without a request to the
    // store, which keeps its checkpoints and pointer, and the store can then be removed. A fork can't (ADR-0260
    // point 22).
    @Test func aMachineStopsRoamingHereWithoutItsStore() async throws {
        let a = Mac("Studio")
        let b = Mac("Air")
        let fake = try await Self.store(a, b)
        let id = Self.linux("box", on: a, chunks: [1])
        let roamingID = try await a.enable("box").roamingID
        await a.roaming.historiesEnded()
        _ = try await b.moveHere(roamingID, force: RoamingPointer.Force(mac: try a.me, sequence: 1))
        await b.roaming.historiesEnded()
        #expect(await Self.problem { try await a.checkpoint("box") } != nil, "this Mac reads the forced move")
        let stored = fake.keys
        let asked = fake.requests.count
        try a.credentials.removeCredential(store: "home")
        try b.credentials.removeCredential(store: "home")

        let fork = await Self.problem { try await a.machine(.disable(machine: "box", local: true)) }
        let local = try await b.machine(.disable(machine: "box", local: true))

        #expect(fork == .parked(machine: "box"))
        #expect(a.library.machine(id)?.configuration.roaming != nil)
        #expect(local.place == .missing && local.roamingID == roamingID)
        #expect(fake.requests.count == asked, "no request reaches the store")
        #expect(fake.keys == stored)
        #expect(b.library.machine(id)?.configuration.roaming == nil)
        #expect(b.record(roamingID) == nil)
        _ = try await b.roaming.roaming(.removeStore("home"))
        #expect(b.records.all.isEmpty)
    }

    // Without the store's records a machine here would start nowhere: removing the store waits for its park
    // (ADR-0260 point 22).
    @Test func aStoreWithAMachineHereIsRemovedOnlyOnceItIsParked() async throws {
        let a = Mac("Studio")
        let fake = try await Self.store(a)
        Self.linux("box", on: a, chunks: [1])
        _ = try await a.enable("box")
        await a.roaming.historiesEnded()

        await #expect(
            throws: ServiceError.roaming(
                .machinesFirst(store: "home", RoamingMachinesFirst(change: .removeStore, here: ["box"])))
        ) {
            try await a.roaming.roaming(.removeStore("home"))
        }

        #expect(try await a.status().map(\.place) == [.thisMac])
        _ = try await a.park("box")
        _ = try await a.roaming.roaming(.removeStore("home"))
        #expect(a.records.all.isEmpty)
        #expect(fake.keys.contains { $0.hasSuffix("/pointer.json") }, "the machine stays in the store")
    }

    // A checkpoint of a machine in another store ends while the store's removal looks for its machines here.
    @Test func aStoresRemovalKeepsWhatAnotherRequestSavedMeanwhile() async throws {
        let a = Mac("Studio")
        _ = try await Self.store(a)
        let id = Self.linux("box", on: a, chunks: [1])
        let roamingID = try await a.enable("box").roamingID
        await a.roaming.historiesEnded()
        a.library.remove(id)
        let me = try a.me
        var other = try #require(a.records.all.first)
        other.name = "work"
        let before = other
        other.machines[0].highest += 1
        let after = other
        try a.records.save(a.records.all + [before], device: me)
        a.library.beforeLookup { try? a.records.save(a.records.all.filter { $0.name == "home" } + [after], device: me) }
        #expect(a.record(roamingID) != nil)

        _ = try await a.roaming.roaming(.removeStore("home"))

        #expect(a.records.all == [after])
    }

    // A Mac that joins again with the store's recovery key after a replaced roster takes the store's rosters, and goes
    // on with the machines it has (ADR-0260 point 7).
    @Test func aMacThatJoinsAgainAfterAReplacedRosterKeepsItsMachines() async throws {
        let a = Mac("Studio")
        let b = Mac("Air")
        let fake = FakeS3()
        let secret = try await RoamingTests.made(fake, by: a)
        try await RoamingTests.joined(b, fake, approvedBy: a)
        let id = Self.linux("box", on: b, chunks: [1])
        let roamingID = try await b.enable("box").roamingID
        await b.roaming.historiesEnded()
        let chain = try RoamingTests.chain(fake)
        let one = try #require(chain.roster(1))
        let fork = try Roster.sign(
            Roster.Content(
                store: one.store, number: 2, previous: one.sha256, recovery: one.recovery, macs: chain.newest.macs,
                names: [:]),
            by: [try a.device.signingKey])
        fake.put(fork.bytes, at: RoamingTests.key("rosters/2.json"))
        let replaced = RoamingProblem.rosterReplaced(store: "home", number: 2)
        #expect(await Self.problem { try await b.checkpoint("box") } == replaced)

        _ = try await b.join(recoveryKey: secret)

        b.library.change(id) { $0.disks["disk.img"] = Self.disk([2]) }
        #expect(try await b.checkpoint("box").sequence == 2)
        #expect(try Self.pointer(fake, roamingID).mac == (try b.me))
    }

    @Test func anEnableThatStoppedIsDisabledOnItsMac() async throws {
        let a = Mac("Studio")
        let fake = try await Self.store(a)
        let id = Self.linux("box", on: a, chunks: [1, 2])
        let enabling = Task {
            try await a.roaming.roaming(.enable(machine: "box", store: "home")) { progress in
                if (progress.fraction ?? 0) > 0 {
                    withUnsafeCurrentTask { $0?.cancel() }
                }
            }
        }
        _ = await enabling.result
        let roamingID = try #require(a.library.machine(id)?.configuration.roaming?.roamingID)
        #expect(a.library.machine(id)?.configuration.roaming?.mac == nil)
        #expect(fake.object(at: Self.pointerKey(roamingID)) == nil)

        let disabled = try await a.machine(.disable(machine: "box", local: false))

        #expect(disabled.place == .missing)
        #expect(a.library.machine(id)?.configuration.roaming == nil)
        #expect(fake.keys.filter { $0.contains(roamingID) }.isEmpty)
    }

    // MARK: - Rollback

    // A pointer serialized again is the one this Mac kept: no rollback, and the checkpoint goes on (ADR-0260 point 6).
    @Test func aPointerSerializedAgainIsThePointerThisMacKept() async throws {
        let a = Mac("Studio")
        let fake = try await Self.store(a)
        Self.linux("box", on: a, chunks: [1])
        let roamingID = try await a.enable("box").roamingID
        await a.roaming.historiesEnded()
        let key = Self.pointerKey(roamingID)
        fake.put(try RoamingTests.reserialized(#require(fake.object(at: key))), at: key)

        let saved = try await a.checkpoint("box")

        #expect(saved.sequence == 2 && a.securityEvents.isEmpty)
    }

    @Test func theMachinesMacAnswersARolledBackPointerAndHeadsItsObjects() async throws {
        let a = Mac("Studio")
        let fake = try await Self.store(a)
        let id = Self.linux("box", on: a, chunks: [1])
        let roamingID = try await a.enable("box").roamingID
        let first = try #require(fake.object(at: Self.pointerKey(roamingID)))
        a.library.change(id) { $0.disks["disk.img"] = Self.disk([2]) }
        _ = try await a.checkpoint("box")
        await a.roaming.historiesEnded()
        fake.put(first, at: Self.pointerKey(roamingID))
        let gone = try Self.chunkKey(a, id, fill: 2)
        fake.delete(at: gone)

        let saved = try await a.checkpoint("box")

        #expect(saved.sequence == 4)
        #expect(a.securityEvents == [.pointerRollback, .rollbackAnswered])
        #expect(
            a.library.events.map { $0.1 } == [
                .roamingRollback(store: "home", held: 2, found: 1, answered: false),
                .roamingRollback(store: "home", held: 2, found: 1, answered: true),
            ])
        #expect(fake.object(at: gone) != nil)
        let statuses = try await a.status()
        #expect(statuses.map(\.place) == [.thisMac] && statuses.first?.problem == nil)
    }

    // A Mac that joins again after a replaced roster keeps the epochs it sent since: their key protectors are sealed
    // again for the new chain, which another Mac opens, and no new epoch takes their number (ADR-0260 points 7 and 15).
    @Test func aJoinAfterAReplacedRosterKeepsTheEpochsThisMacSent() async throws {
        let a = Mac("Studio")
        let b = Mac("Air")
        let c = Mac("Mini")
        let fake = FakeS3()
        let secret = try await RoamingTests.made(fake, by: a)
        try await RoamingTests.joined(b, fake, approvedBy: a)
        try await RoamingTests.joined(c, fake, approvedBy: a)
        let id = Self.linux("box", on: a, chunks: [1])
        let roamingID = try await a.enable("box").roamingID
        _ = try await a.remove(c)
        a.library.change(id) { $0.disks["disk.img"] = Self.disk([2]) }
        _ = try await a.checkpoint("box")
        await a.roaming.historiesEnded()
        let sent = try Self.sent(fake, a, id, roamingID)
        #expect(sent.count == 2, "the removal began an epoch")
        let three = try #require(try RoamingTests.chain(fake).roster(3))
        let four = try RoamingTests.chain(fake).newest
        // Another Mac in it, so that what this Mac sealed for its own roster 4 has other recipients.
        let spare = RoamingMac(try Mac("Spare").device, approvedBy: try b.me)
        let replacing = try Roster.sign(
            Roster.Content(
                store: four.store, number: 4, previous: three.sha256, recovery: four.recovery,
                macs: four.macs + [spare], names: [:], removed: four.removed),
            by: [try b.device.signingKey])
        fake.put(replacing.bytes, at: RoamingTests.key("rosters/4.json"))
        let replaced = ServiceError.roaming(.rosterReplaced(store: "home", number: 4))
        #expect(try await a.devices().problem == replaced.explanation)

        _ = try await a.join(recoveryKey: secret)

        for (epoch, key) in sent {
            #expect(try Self.storeKey(fake, roamingID, epoch: epoch, openedBy: b) == key, "epoch \(epoch)")
        }
        a.library.change(id) { $0.disks["disk.img"] = Self.disk([3]) }
        _ = try await a.checkpoint("box")
        await a.roaming.historiesEnded()
        let kept = try #require(a.library.machine(id)?.keys?.epochs)
        for (epoch, key) in sent {
            #expect(kept[epoch] == key, "epoch \(epoch)")
        }
        _ = try await a.park("box")
        #expect(try await b.moveHere(roamingID).place == .thisMac)
    }

    // A Mac whose rosters ran past the replaced one, its machine's epoch begun on the last of them, joins again: the
    // epoch is sealed again for the shorter new chain, beginning on a roster it holds, and the machine goes on there
    // (ADR-0260 points 7 and 15).
    @Test func aJoinAfterALongerReplacedChainKeepsTheEpochBegunPastIt() async throws {
        let a = Mac("Studio")
        let b = Mac("Air")
        let fake = FakeS3()
        let secret = try await RoamingTests.made(fake, by: a)
        try await RoamingTests.joined(b, fake, approvedBy: a)
        for name in ["Mini", "Pro", "Book"] {
            try await RoamingTests.joined(Mac(name), fake, approvedBy: a)
        }
        let id = Self.linux("box", on: a, chunks: [1])
        let roamingID = try await a.enable("box").roamingID
        await a.roaming.historiesEnded()
        let sent = try Self.sent(fake, a, id, roamingID)
        for number in 3...5 {
            fake.delete(at: RoamingTests.key("rosters/\(number).json"))
        }
        let spare = Mac("Spare")
        _ = try await spare.add(fake)
        _ = try await spare.join()
        #expect(try await b.approve(spare).roster == 3)

        _ = try await a.join(recoveryKey: secret)

        #expect(try Self.storeKey(fake, roamingID, epoch: 2, openedBy: b) == sent[2])
        let protector = try Self.keyProtector(fake, roamingID, epoch: 2)
        #expect(protector.roster == 4 && protector.began <= 2)
        _ = try await a.checkpoint("box")
        _ = try await a.park("box")
        #expect(try await b.moveHere(roamingID).place == .thisMac)
    }

    // The new chain removed a Mac that the replaced roster, under which this Mac's machine began its epoch, still
    // named: the epoch sealed again for the new chain begins before that removal, so the next checkpoint uses a key
    // the removed Mac never had (ADR-0260 points 7 and 15).
    @Test func aRemovalOnlyTheReplacingChainMadeEndsTheEpochTheRemovedMacHeld() async throws {
        let a = Mac("Studio")
        let b = Mac("Air")
        let w = Mac("Mini")
        let fake = FakeS3()
        let secret = try await RoamingTests.made(fake, by: a)
        try await RoamingTests.joined(b, fake, approvedBy: a)
        try await RoamingTests.joined(w, fake, approvedBy: a)
        _ = try await b.devices()
        try await RoamingTests.joined(Mac("Pro"), fake, approvedBy: a)
        let id = Self.linux("box", on: a, chunks: [1])
        let roamingID = try await a.enable("box").roamingID
        await a.roaming.historiesEnded()
        #expect(try Self.storeKey(fake, roamingID, epoch: 2, openedBy: w).count == MachineKey.size)
        fake.delete(at: RoamingTests.key("rosters/4.json"))
        #expect(try await b.remove(w).roster == 4)

        _ = try await a.join(recoveryKey: secret)
        a.library.change(id) { $0.disks["disk.img"] = Self.disk([2]) }
        _ = try await a.checkpoint("box")

        let used = try #require(a.library.machine(id)?.keys?.epochs.keys.max())
        #expect(used > 2, "Mini holds epoch 2's key")
        let protector = try Self.keyProtector(fake, roamingID, epoch: used)
        #expect(!protector.recipients.contains(try w.device.recipient.kid))
        _ = try await a.park("box")
        #expect(try await b.moveHere(roamingID).place == .thisMac)
    }

    // A join whose roster landed but whose reseal stopped ends it at its next try, or at the machine's next request:
    // the machine keeps every epoch it sent (ADR-0260 point 7).
    @Test(arguments: [true, false])
    func aJoinThatStoppedBeforeItsResealEndsItLater(joinsAgain: Bool) async throws {
        let a = Mac("Studio")
        let b = Mac("Air")
        let fake = FakeS3()
        let secret = try await RoamingTests.made(fake, by: a)
        try await RoamingTests.joined(b, fake, approvedBy: a)
        try await RoamingTests.joined(Mac("Mini"), fake, approvedBy: a)
        let id = Self.linux("box", on: a, chunks: [1])
        let roamingID = try await a.enable("box").roamingID
        await a.roaming.historiesEnded()
        let sent = try Self.sent(fake, a, id, roamingID)
        fake.delete(at: RoamingTests.key("rosters/3.json"))
        let spare = Mac("Spare")
        _ = try await spare.add(fake)
        _ = try await spare.join()
        #expect(try await b.approve(spare).roster == 3)
        fake.failNext(
            [.status(403)], method: "PUT", at: RoamingTests.key(RoamingObjectKey.keyProtector(roamingID, epoch: 2)))
        await #expect(throws: ServiceError.self) { try await a.join(recoveryKey: secret) }
        #expect(a.records.all.first?.rejoin != nil)

        if joinsAgain {
            _ = try await a.join(recoveryKey: secret)
        }
        _ = try await a.checkpoint("box")

        #expect(a.records.all.first?.rejoin == nil)
        #expect(try Self.storeKey(fake, roamingID, epoch: 2, openedBy: b) == sent[2])
        _ = try await a.park("box")
        #expect(try await b.moveHere(roamingID).place == .thisMac)
    }

    // A Mac that only the replaced rosters named, and that the new chain removed, signed every key protector there
    // when it let another Mac in: the join seals each again for the new chain all the same, so the epochs this Mac
    // sent stay its own to open, and another Mac's (ADR-0260 points 7 and 15).
    @Test func aJoinKeepsTheEpochsAMacTheNewChainRemovedSealedLast() async throws {
        let a = Mac("Studio")
        let b = Mac("Air")
        let w = Mac("Mini")
        let fake = FakeS3()
        let secret = try await RoamingTests.made(fake, by: a)
        try await RoamingTests.joined(b, fake, approvedBy: a)
        try await RoamingTests.joined(w, fake, approvedBy: a)
        _ = try await b.devices()
        let id = Self.linux("box", on: a, chunks: [1])
        let roamingID = try await a.enable("box").roamingID
        await a.roaming.historiesEnded()
        let sent = try Self.sent(fake, a, id, roamingID)
        try await RoamingTests.joined(Mac("Pro"), fake, approvedBy: w)
        #expect(try await a.devices().roster == 4)
        #expect(try Self.keyProtector(fake, roamingID, epoch: 2).signer == w.device.deviceID.hexText)
        fake.delete(at: RoamingTests.key("rosters/4.json"))
        #expect(try await b.remove(w).roster == 4)

        _ = try await a.join(recoveryKey: secret)

        for (epoch, key) in sent {
            #expect(try Self.storeKey(fake, roamingID, epoch: epoch, openedBy: a) == key, "epoch \(epoch)")
            #expect(try Self.storeKey(fake, roamingID, epoch: epoch, openedBy: b) == key, "epoch \(epoch)")
        }
        a.library.change(id) { $0.disks["disk.img"] = Self.disk([2]) }
        _ = try await a.checkpoint("box")
        _ = try await a.park("box")
        #expect(try await b.moveHere(roamingID).place == .thisMac)
    }

    // Mini, which the new chain removed, keeps the store's credential and puts a key protector of its own above box's
    // epoch, sealed for the replaced roster that named it. The join seals it again for the new chain as one begun before
    // the fork, so the next checkpoint goes out in a new epoch with a key of Studio's (ADR-0260 points 7 and 15).
    @Test func aKeyProtectorAMacOnlyTheReplacedChainNamedPutIsNeverTaken() async throws {
        let a = Mac("Studio")
        let b = Mac("Air")
        let w = Mac("Mini")
        let fake = FakeS3()
        let secret = try await RoamingTests.made(fake, by: a)
        try await RoamingTests.joined(b, fake, approvedBy: a)
        try await RoamingTests.joined(w, fake, approvedBy: a)
        _ = try await b.devices()
        let id = Self.linux("box", on: a, chunks: [1])
        let roamingID = try await a.enable("box").roamingID
        await a.roaming.historiesEnded()
        try await RoamingTests.joined(Mac("Pro"), fake, approvedBy: w)
        #expect(try await a.devices().roster == 4)
        let replaced = try RoamingTests.chain(fake).newest
        fake.delete(at: RoamingTests.key("rosters/4.json"))
        #expect(try await b.remove(w).roster == 4)
        let chosen = MachineKey.make()
        let planted = try RoamingKeyProtector.seal(
            chosen, roamingID: roamingID, epoch: 3, began: 4, for: replaced, signedBy: RoamingSigner(w.device))
        fake.put(planted.bytes, at: RoamingTests.key(RoamingObjectKey.keyProtector(roamingID, epoch: 3)))

        _ = try await a.join(recoveryKey: secret)
        a.library.change(id) { $0.disks["disk.img"] = Self.disk([2]) }
        _ = try await a.checkpoint("box")

        #expect(try Self.keyProtector(fake, roamingID, epoch: 3).began <= 3)
        let used = try #require(a.library.machine(id)?.keys?.epochs)
        #expect(used.keys.max() == 4 && used[4] != chosen, "Mini chose epoch 3's key")
    }

    // Studio and Air each hold a machine. Studio let Mini in, which sealed both machines' keys for it too, removed it
    // and checkpointed box in a new epoch. Mini, with the store's credential, deleted both rosters, and Air, still
    // behind them, let Pro in over them, so that only a join of Studio's with the recovery key opens dev again.
    struct Forked {
        let a: Mac
        let b: Mac
        let mini: Mac
        let fake: FakeS3
        let secret: Data
        let box: VirtualMachineID
        let boxID: String
        let dev: VirtualMachineID
        let devID: String
        // Each machine's first epoch, whose key Mini held.
        let held: [Data]
        // What Studio sent of box before the join, and Air of dev.
        let sent: [UInt64: Data]
        let devSent: [UInt64: Data]
    }

    static func forked() async throws -> Forked {
        let a = Mac("Studio")
        let b = Mac("Air")
        let mini = Mac("Mini")
        let fake = FakeS3()
        let secret = try await RoamingTests.made(fake, by: a)
        try await RoamingTests.joined(b, fake, approvedBy: a)
        let box = linux("box", on: a, chunks: [1])
        let boxID = try await a.enable("box").roamingID
        let dev = linux("dev", on: b, chunks: [1])
        let devID = try await b.enable("dev").roamingID
        await a.roaming.historiesEnded()
        await b.roaming.historiesEnded()
        try await RoamingTests.joined(mini, fake, approvedBy: a)
        let held = [
            try storeKey(fake, boxID, epoch: 2, openedBy: mini), try storeKey(fake, devID, epoch: 2, openedBy: mini),
        ]
        _ = try await a.remove(mini)
        a.library.change(box) { $0.disks["disk.img"] = disk([2]) }
        _ = try await a.checkpoint("box")
        await a.roaming.historiesEnded()
        let sent = try Self.sent(fake, a, box, boxID)
        #expect(sent.keys.sorted() == [2, 3], "the removal began an epoch")
        for number in 3...4 {
            fake.delete(at: RoamingTests.key("rosters/\(number).json"))
        }
        let pro = Mac("Pro")
        _ = try await pro.add(fake)
        _ = try await pro.join()
        #expect(try await b.approve(pro).roster == 3)
        return Forked(
            a: a, b: b, mini: mini, fake: fake, secret: secret, box: box, boxID: boxID, dev: dev, devID: devID,
            held: held, sent: sent, devSent: try Self.sent(fake, b, dev, devID))
    }

    // Mini held both machines' epoch 2, and no removal in the new chain ends it: the join's roster ends every epoch
    // begun before it, so Air's checkpoints of dev take a new one, again once Mini deletes the first (ADR-0260 points 7
    // and 15).
    @Test func aJoinEndsEveryEpochAMacOnlyTheReplacedRostersNamedHeld() async throws {
        let forked = try await Self.forked()
        let (b, fake) = (forked.b, forked.fake)

        _ = try await forked.a.join(recoveryKey: forked.secret)
        _ = try await b.checkpoint("dev")
        let first = try #require(b.library.machine(forked.dev)?.keys?.epochs.keys.max())
        fake.delete(at: RoamingTests.key(RoamingObjectKey.keyProtector(forked.devID, epoch: first)))
        b.library.change(forked.dev) { $0.disks["disk.img"] = Self.disk([3]) }
        _ = try await b.checkpoint("dev")

        #expect(try RoamingTests.chain(fake).epochsFrom == 4)
        let used = try #require(b.library.machine(forked.dev)?.keys?.epochs)
        let newest = try #require(used.keys.max())
        #expect(first == 3 && newest == 4)
        let mini = try forked.mini.device.recipient.kid
        for epoch in [first, newest] {
            #expect(!forked.held.contains(try #require(used[epoch])), "epoch \(epoch)")
        }
        let protector = try Self.keyProtector(fake, forked.devID, epoch: newest)
        #expect(protector.began == 4 && !protector.recipients.contains(mini))
    }

    // Air, behind the rosters that let Mini and Spare in and removed Spare, let Pro in over them. Studio joins first,
    // then Mini, whose machine went out last in an epoch Spare held: the join's reseal stopping or not, Mini's next
    // checkpoint takes a new epoch (ADR-0260 points 7 and 15).
    @Test(arguments: [false, true])
    func aMacOutsideTheNewChainTakesANewEpochOnceItJoins(resealStops: Bool) async throws {
        let a = Mac("Studio")
        let b = Mac("Air")
        let c = Mac("Mini")
        let y = Mac("Spare")
        let fake = FakeS3()
        let secret = try await RoamingTests.made(fake, by: a)
        try await RoamingTests.joined(b, fake, approvedBy: a)
        try await RoamingTests.joined(c, fake, approvedBy: a)
        let id = Self.linux("dev", on: c, chunks: [1])
        let roamingID = try await c.enable("dev").roamingID
        await c.roaming.historiesEnded()
        try await RoamingTests.joined(y, fake, approvedBy: a)
        let held = try Self.storeKey(fake, roamingID, epoch: 2, openedBy: y)
        _ = try await a.remove(y)
        for number in 3...5 {
            fake.delete(at: RoamingTests.key("rosters/\(number).json"))
        }
        let pro = Mac("Pro")
        _ = try await pro.add(fake)
        _ = try await pro.join()
        #expect(try await b.approve(pro).roster == 3)
        _ = try await a.join(recoveryKey: secret)

        if resealStops {
            fake.failNext(
                [.status(403)], method: "PUT", at: RoamingTests.key(RoamingObjectKey.keyProtector(roamingID, epoch: 2)))
            await #expect(throws: ServiceError.self) { try await c.join(recoveryKey: secret) }
        } else {
            _ = try await c.join(recoveryKey: secret)
        }
        c.library.change(id) { $0.disks["disk.img"] = Self.disk([2]) }
        _ = try await c.checkpoint("dev")

        let used = try #require(c.library.machine(id)?.keys?.epochs)
        let newest = try #require(used.keys.max())
        #expect(newest == 3 && used[newest] != held)
        let protector = try Self.keyProtector(fake, roamingID, epoch: newest)
        #expect(!protector.recipients.contains(try y.device.recipient.kid))
    }

    enum Reenable: CaseIterable, Sendable {
        case afterDisable, afterLostPointer
    }

    // Studio let Mini in, which got box's key, and removed it. Box roams again before any checkpoint since, after a
    // disable, or after Mini deleted its pointer and key protector: the enable takes a new epoch with a key Mini never
    // held (ADR-0260 points 6 and 15).
    @Test(arguments: Reenable.allCases)
    func anEnableAfterARemovalTakesAKeyTheRemovedMacNeverHeld(_ reenable: Reenable) async throws {
        let a = Mac("Studio")
        let b = Mac("Air")
        let w = Mac("Mini")
        let fake = try await Self.store(a, b)
        let id = Self.linux("box", on: a, chunks: [1])
        let roamingID = try await a.enable("box").roamingID
        await a.roaming.historiesEnded()
        try await RoamingTests.joined(w, fake, approvedBy: a)
        let held = try Self.storeKey(fake, roamingID, epoch: 2, openedBy: w)
        _ = try await a.remove(w)
        switch reenable {
        case .afterDisable:
            _ = try await a.machine(.disable(machine: "box", local: false))
        case .afterLostPointer:
            fake.delete(at: Self.pointerKey(roamingID))
            fake.delete(at: RoamingTests.key(RoamingObjectKey.keyProtector(roamingID, epoch: 2)))
        }

        let enabled = try await a.enable("box")

        let used = try #require(a.library.machine(id)?.keys?.epochs)
        let newest = try #require(used.keys.max())
        #expect(newest == 3 && used[newest] != held)
        let protector = try Self.keyProtector(fake, enabled.roamingID, epoch: newest)
        #expect(!protector.recipients.contains(try w.device.recipient.kid))
    }

    // Someone with the store's credential puts key protectors at numbers no rotation reaches, Studio's signature on
    // them or not: they are no machine's, and the next epoch follows box's own. A Mac of the store that signs one at
    // the last number leaves box no next epoch, which a checkpoint that needs one says (ADR-0260 point 14).
    @Test func anEpochPastTheLastOneIsNoKeyProtector() async throws {
        let a = Mac("Studio")
        let b = Mac("Air")
        let fake = try await Self.store(a, b)
        let id = Self.linux("box", on: a, chunks: [1])
        let roamingID = try await a.enable("box").roamingID
        await a.roaming.historiesEnded()
        _ = try await a.remove(b)
        let newest = try RoamingTests.chain(fake).newest
        for (epoch, signer) in [(UInt64.max, a), (UInt64.max - 1, b), (RoamingObjectKey.lastEpoch + 1, a)] {
            let planted = try RoamingKeyProtector.seal(
                MachineKey.make(), roamingID: roamingID, epoch: epoch, began: newest.number, for: newest,
                signedBy: RoamingSigner(signer.device))
            fake.put(planted.bytes, at: RoamingTests.key(RoamingObjectKey.keyProtector(roamingID, epoch: epoch)))
        }

        _ = try await a.checkpoint("box")

        #expect(a.library.machine(id)?.index?.epoch == 3)
        let mini = Mac("Mini")
        try await RoamingTests.joined(mini, fake, approvedBy: a)
        let approved = try RoamingTests.chain(fake).newest
        let last = try RoamingKeyProtector.seal(
            MachineKey.make(), roamingID: roamingID, epoch: RoamingObjectKey.lastEpoch, began: approved.number,
            for: approved, signedBy: RoamingSigner(mini.device))
        fake.put(
            last.bytes,
            at: RoamingTests.key(RoamingObjectKey.keyProtector(roamingID, epoch: RoamingObjectKey.lastEpoch)))
        _ = try await a.checkpoint("box")
        _ = try await a.remove(mini)
        let refused = await Self.problem { try await a.checkpoint("box") }
        #expect(refused == .storeDamaged(store: "home", reason: .keysUsedUp(machine: "box")))
    }

    enum Send: CaseIterable, Sendable {
        case checkpoint, park, enable
    }

    // Someone with the store's credential puts an object at the number before the last and deletes box's newest key
    // protector twice: what doesn't verify takes no number, so box's epochs follow its own and every send goes on
    // (ADR-0260 points 14 and 15).
    @Test(arguments: Send.allCases)
    func anObjectThatIsNoKeyProtectorTakesNoEpochNumber(before send: Send) async throws {
        let a = Mac("Studio")
        let fake = try await Self.store(a)
        let id = Self.linux("box", on: a, chunks: [1])
        let roamingID = try await a.enable("box").roamingID
        await a.roaming.historiesEnded()
        let planted = RoamingObjectKey.lastEpoch - 1
        fake.put(Data("{}".utf8), at: RoamingTests.key(RoamingObjectKey.keyProtector(roamingID, epoch: planted)))
        let first = try #require(a.library.machine(id)?.keys?.epochs.keys.max())
        for (lost, fill) in [(first, UInt8(2)), (first + 1, 3)] {
            fake.delete(at: RoamingTests.key(RoamingObjectKey.keyProtector(roamingID, epoch: lost)))
            // As the attack had it: the epoch above the planted one is the one to delete next.
            fake.delete(at: RoamingTests.key(RoamingObjectKey.keyProtector(roamingID, epoch: planted + 1)))
            a.library.change(id) { $0.disks["disk.img"] = Self.disk([fill]) }
            if fill == 2 {
                _ = try await a.checkpoint("box")
                await a.roaming.historiesEnded()
            }
        }

        switch send {
        case .checkpoint:
            _ = try await a.checkpoint("box")
            #expect(Self.epochs(fake, roamingID) == [first + 2, planted])
        case .park:
            _ = try await a.park("box")
            #expect(Self.epochs(fake, roamingID) == [first + 2, planted])
        case .enable:
            _ = try await a.machine(.disable(machine: "box", local: false))
            let again = try await a.enable("box").roamingID
            #expect(Self.epochs(fake, again) == [first + 2])
        }
    }

    // Someone put a key protector, sealed for the newest roster, at the number of box's newest epoch with another key:
    // Studio's key of that epoch stays, and its checkpoint takes the next one (ADR-0260 points 15 and 16).
    @Test func aCheckpointNeverReplacesAKeyThisMacHolds() async throws {
        let a = Mac("Studio")
        let b = Mac("Air")
        let fake = try await Self.store(a, b)
        let id = Self.linux("box", on: a, chunks: [1])
        let roamingID = try await a.enable("box").roamingID
        await a.roaming.historiesEnded()
        let held = try #require(a.library.machine(id)?.keys?.epochs)
        let epoch = try #require(held.keys.max())
        let newest = try RoamingTests.chain(fake).newest
        let other = try RoamingKeyProtector.seal(
            MachineKey.make(), roamingID: roamingID, epoch: epoch, began: newest.number, for: newest,
            signedBy: RoamingSigner(b.device))
        fake.put(other.bytes, at: RoamingTests.key(RoamingObjectKey.keyProtector(roamingID, epoch: epoch)))
        a.library.change(id) { $0.disks["disk.img"] = Self.disk([2]) }

        _ = try await a.checkpoint("box")

        let keys = try #require(a.library.machine(id)?.keys?.epochs)
        #expect(keys[epoch] == held[epoch] && keys.keys.max() == epoch + 1)
        #expect(a.library.machine(id)?.index?.epoch == epoch + 1)
    }

    // Studio lets Mini in and seals dev's epoch again for it while Air reads the rosters: Air reads them again rather
    // than start an epoch of its own (ADR-0260 point 15).
    @Test func aKeyProtectorSealedForALaterRosterHasTheRostersReadFirst() async throws {
        let a = Mac("Studio")
        let b = Mac("Air")
        let fake = try await Self.store(a, b)
        let id = Self.linux("dev", on: b, chunks: [1])
        let roamingID = try await b.enable("dev").roamingID
        await b.roaming.historiesEnded()
        let protector = RoamingTests.key(RoamingObjectKey.keyProtector(roamingID, epoch: 2))
        let before = try #require(fake.object(at: protector))
        try await RoamingTests.joined(Mac("Mini"), fake, approvedBy: a)
        let three = RoamingTests.key("rosters/3.json")
        let roster = try #require(fake.object(at: three))
        let resealed = try #require(fake.object(at: protector))
        fake.delete(at: three)
        fake.put(before, at: protector)
        fake.before("GET", at: protector) {
            fake.put(roster, at: three)
            fake.put(resealed, at: protector)
        }
        b.library.change(id) { $0.disks["disk.img"] = Self.disk([2]) }

        _ = try await b.checkpoint("dev")

        #expect(b.library.machine(id)?.index?.epoch == 2)
        #expect(Self.epochs(fake, roamingID) == [2])
    }

    // The answer to the roster with which Studio lets Book in comes late. Air removed Mini meanwhile, and Studio's
    // checkpoint read its roster: the late answer takes back neither the record's rosters nor the send's, so Mini reads
    // nothing of the checkpoint.
    @Test func anAnswerThatComesLateTakesNoRosterBack() async throws {
        let (landed, choosing, saved) = (CountWatch(), CountWatch(), CountWatch())
        let late = S3RoamingStores(backoff: .zero) { request, bounds in
            let answer = Result { try RoamingTests.answer(request, within: bounds) }
            let (path, query) = (request.url?.path ?? "", request.url?.query ?? "")
            if request.httpMethod == "PUT", path.hasSuffix("/rosters/4.json") {
                landed.add()
                _ = await choosing.until { $0 > 0 }
            } else if landed.count > 0, path.hasSuffix("/keys/2.json") {
                // The checkpoint read the rosters and lists the epochs it chooses from.
                choosing.add()
                _ = await saved.until { $0 > 0 }
            } else if query.contains("delimiter=") {
                // The approval saved what it made, and lists the machines whose keys it seals again.
                saved.add(choosing.count)
            }
            return try answer.get()
        }
        let (a, b, c, d) = (Mac("Studio", stores: late), Mac("Air"), Mac("Mini"), Mac("Book"))
        let fake = try await Self.store(a, b, c)
        let id = Self.linux("box", on: a, chunks: [1])
        let roamingID = try await a.enable("box").roamingID
        await a.roaming.historiesEnded()
        #expect(a.library.machine(id)?.index?.epoch == 2)
        _ = try await d.add(fake)
        _ = try await d.join()
        a.library.change(id) { $0.disks["disk.img"] = Self.disk([2]) }

        let approval = Task { try await a.approve(d) }
        let approved = await landed.until { $0 > 0 }
        #expect(approved)
        #expect(try await b.remove(c).roster == 5)
        _ = try await a.checkpoint("box")
        _ = try await approval.value

        #expect(a.records.all.first?.rosters.count == 5)
        #expect(a.library.machine(id)?.index?.epoch == 3)
        #expect(throws: (any Error).self) { try Self.storeKey(fake, roamingID, epoch: 3, openedBy: c) }
    }

    // Studio sends box in a new epoch. At its number is an object of Mini's for a roster past the newest, so Studio
    // reads the rosters again and finds Air's removal of Mini: the key protector it had made names Mini, and the send
    // takes another.
    @Test func anEpochMadeForTheRosterBeforeTheOneJustReadIsNotTaken() async throws {
        let (a, b, c, d) = (Mac("Studio"), Mac("Air"), Mac("Mini"), Mac("Book"))
        let fake = try await Self.store(a, b, c, d)
        let id = Self.linux("box", on: a, chunks: [1])
        let roamingID = try await a.enable("box").roamingID
        await a.roaming.historiesEnded()
        _ = try await a.remove(d)
        let before = Self.contents(fake)
        _ = try await b.remove(c)
        let six = RoamingTests.key("rosters/6.json")
        let removal = try #require(fake.object(at: six))
        Self.restore(before, in: fake)
        var far = try RoamingTests.chain(fake)
        for _ in 0..<2 {
            let newest = far.newest
            try far.append(
                Roster.sign(
                    Roster.Content(
                        store: newest.store, number: newest.number + 1, previous: newest.sha256,
                        recovery: newest.recovery, macs: newest.macs, names: [:]),
                    by: [c.device.signingKey]))
        }
        let planted = try RoamingKeyProtector.seal(
            MachineKey.make(), roamingID: roamingID, epoch: 3, began: 7, for: far.newest,
            signedBy: RoamingSigner(c.device))
        let three = RoamingTests.key(RoamingObjectKey.keyProtector(roamingID, epoch: 3))
        fake.before("PUT", at: three) {
            fake.put(removal, at: six)
            fake.put(planted.bytes, at: three)
        }
        a.library.change(id) { $0.disks["disk.img"] = Self.disk([2]) }

        _ = try await a.checkpoint("box")

        #expect(a.library.machine(id)?.index?.epoch == 4)
        #expect(throws: (any Error).self) { try Self.storeKey(fake, roamingID, epoch: 4, openedBy: c) }
    }

    // Studio's checkpoint of box began before the store's rosters were replaced, and its join ended while the checkpoint
    // read box's key protectors. The checkpoint finds the fork and stops, and the record keeps the chain the join took
    // (ADR-0260 point 7).
    @Test func aRefreshThatFindsAForkLeavesTheRecordOfTheJoinThatEndedIt() async throws {
        let forked = try await Self.forked()
        let (a, b, fake) = (forked.a, forked.b, forked.fake)
        let me = try a.me
        let before = a.records.all
        let held = try #require(before.first?.rosters)
        var unforked = Self.contents(fake)
        for (index, roster) in held.enumerated() {
            unforked[RoamingTests.key(RoamingObjectKey.roster(UInt64(index + 1)))] = roster
        }
        _ = try await a.join(recoveryKey: forked.secret)
        let joined = a.records.all
        // Another Mac's approval seals box's epochs for a roster past the ones Studio held before.
        try await RoamingTests.joined(Mac("Book"), fake, approvedBy: b)
        let replaced = Self.contents(fake)
        Self.restore(unforked, in: fake)
        try a.records.save(before, device: me)
        fake.before("GET", at: RoamingTests.key(RoamingObjectKey.keyProtector(forked.boxID, epoch: 3))) {
            Self.restore(replaced, in: fake)
            try? a.records.save(joined, device: me)
        }
        a.library.change(forked.box) { $0.disks["disk.img"] = Self.disk([4]) }

        let found = await Self.problem { try await a.checkpoint("box") }

        #expect(found == .rosterReplaced(store: "home", number: 3))
        #expect(a.records.all.first?.rosters == joined.first?.rosters)
        #expect(a.records.all.first?.rejoin == joined.first?.rejoin)
        _ = try await a.checkpoint("box")
    }

    // Another request of Studio's changes the store's record while the join seals dev's epoch again: the join ends with
    // the record as it is then, not its own copy from before.
    @Test func aJoinEndsWithTheRecordAsItIsNow() async throws {
        let forked = try await Self.forked()
        let a = forked.a
        let me = try a.me
        let protector = RoamingTests.key(RoamingObjectKey.keyProtector(forked.devID, epoch: 2))
        forked.fake.before("PUT", at: protector) {
            var stores = a.records.all
            stores[0].needsProbe = true
            try? a.records.save(stores, device: me)
        }

        _ = try await a.join(recoveryKey: forked.secret)

        #expect(a.records.all.first?.rejoin == nil)
        #expect(a.records.all.first?.needsProbe == true)
    }

    // A machine's request of Studio's reads another roster of the chain its join replaces: the join leaves the record as
    // it is, for the next one to take.
    @Test func aJoinReplacesNoRosterItDidntRead() async throws {
        let forked = try await Self.forked()
        let a = forked.a
        let held = try #require(a.records.all.first?.rosters)
        let next = try RosterChain(bytes: held).newest
        let read = try Roster.sign(
            Roster.Content(
                store: next.store, number: next.number + 1, previous: next.sha256, recovery: next.recovery,
                macs: next.macs, names: [:]),
            by: [a.device.signingKey])
        let me = try a.me
        // The last roster the join reads, after which it lists them.
        forked.fake.before("GET", at: RoamingTests.key("rosters/3.json")) {
            forked.fake.before("GET", at: RoamingTests.key("rosters/4.json")) {
                var stores = a.records.all
                stores[0].rosters.append(read.bytes)
                try? a.records.save(stores, device: me)
            }
        }

        await #expect(throws: ServiceError.self) { try await a.join(recoveryKey: forked.secret) }

        #expect(a.records.all.first?.rosters == held + [read.bytes])
        #expect(a.records.all.first?.rejoin == nil)
    }

    // Where a join that took a replacing chain stops: before its roster, with its roster landed and the answer lost,
    // and in the reseal, with dev's older epoch sealed again and the answer lost.
    enum RejoinStop: CaseIterable, Sendable {
        case beforeTheRoster, afterTheRoster, inTheReseal
    }

    // A join that stops anywhere leaves no epoch Mini held for a checkpoint to take: Air's checkpoint meanwhile goes out
    // in a new one. Air then lets Book in, and Studio's next request ends the join. Every key used since is a new one,
    // and every epoch sent before the join opens on both Macs (ADR-0260 points 7 and 15).
    @Test(arguments: RejoinStop.allCases)
    func aJoinThatStopsAnywhereEndsAtTheNextRequest(at stop: RejoinStop) async throws {
        let forked = try await Self.forked()
        let (a, b, fake) = (forked.a, forked.b, forked.fake)
        let lost =
            [FakeS3.Failure.lostAnswer(committed: true)]
            + Array(repeating: .lostAnswer(committed: false), count: S3Client.attempts - 1)
        switch stop {
        case .beforeTheRoster: fake.failNext([.status(403)], method: "PUT", at: RoamingTests.key("rosters/4.json"))
        case .afterTheRoster: fake.failNext(lost, method: "PUT", at: RoamingTests.key("rosters/4.json"))
        case .inTheReseal:
            fake.failNext(
                lost, method: "PUT", at: RoamingTests.key(RoamingObjectKey.keyProtector(forked.devID, epoch: 2)))
        }
        await #expect(throws: (any Error).self) { try await a.join(recoveryKey: forked.secret) }
        #expect(a.records.all.first?.rejoin != nil)
        b.library.change(forked.dev) { $0.disks["disk.img"] = Self.disk([3]) }
        _ = try await b.checkpoint("dev")
        let book = Mac("Book")
        _ = try await book.add(fake)
        _ = try await book.join()
        _ = try await b.approve(book)

        a.library.change(forked.box) { $0.disks["disk.img"] = Self.disk([3]) }
        _ = try await a.checkpoint("box")
        b.library.change(forked.dev) { $0.disks["disk.img"] = Self.disk([4]) }
        _ = try await b.checkpoint("dev")

        #expect(a.records.all.first?.rejoin == nil)
        let from = try RoamingTests.chain(fake).epochsFrom
        #expect(from >= 4)
        let mini = try forked.mini.device.recipient.kid
        for (mac, id, roamingID, before) in [
            (a, forked.box, forked.boxID, forked.sent), (b, forked.dev, forked.devID, forked.devSent),
        ] {
            let keys = try #require(mac.library.machine(id)?.keys?.epochs)
            for (epoch, key) in keys where !before.keys.contains(epoch) && epoch > 1 {
                let protector = try Self.keyProtector(fake, roamingID, epoch: epoch)
                #expect(!forked.held.contains(key) && !protector.recipients.contains(mini), "epoch \(epoch)")
            }
            let newest = try #require(keys.keys.max())
            #expect(try Self.keyProtector(fake, roamingID, epoch: newest).began >= from)
            for (epoch, key) in before {
                #expect(try Self.storeKey(fake, roamingID, epoch: epoch, openedBy: a) == key, "epoch \(epoch)")
                #expect(try Self.storeKey(fake, roamingID, epoch: epoch, openedBy: b) == key, "epoch \(epoch)")
            }
        }
        _ = try await a.park("box")
        #expect(try await b.moveHere(forked.boxID).place == .thisMac)
    }

    // A second replaced roster before the first join ended: the next join keeps both chains this Mac held, and seals
    // again the epochs either accepted (ADR-0260 point 7).
    @Test func aSecondForkBeforeTheJoinEndedKeepsWhatTheFirstLeftToDo() async throws {
        let a = Mac("Studio")
        let b = Mac("Air")
        let behind = Mac("Mini")
        let fake = FakeS3()
        let secret = try await RoamingTests.made(fake, by: a)
        try await RoamingTests.joined(b, fake, approvedBy: a)
        try await RoamingTests.joined(behind, fake, approvedBy: a)
        _ = try await b.devices()
        let id = Self.linux("box", on: a, chunks: [1])
        let roamingID = try await a.enable("box").roamingID
        await a.roaming.historiesEnded()
        let sent = try Self.sent(fake, a, id, roamingID)
        try await RoamingTests.joined(Mac("Pro"), fake, approvedBy: a)
        fake.delete(at: RoamingTests.key("rosters/4.json"))
        let book = Mac("Book")
        _ = try await book.add(fake)
        _ = try await book.join()
        #expect(try await b.approve(book).roster == 4)
        fake.failNext(
            [.status(403)], method: "PUT", at: RoamingTests.key(RoamingObjectKey.keyProtector(roamingID, epoch: 2)))
        await #expect(throws: ServiceError.self) { try await a.join(recoveryKey: secret) }
        #expect(try RoamingTests.chain(fake).newest.endsEpochs)
        for number in 4...5 {
            fake.delete(at: RoamingTests.key("rosters/\(number).json"))
        }
        let other = Mac("Other")
        _ = try await other.add(fake)
        _ = try await other.join()
        #expect(try await behind.approve(other).roster == 4)
        await #expect(throws: ServiceError.roaming(.rosterReplaced(store: "home", number: 4))) {
            try await a.checkpoint("box")
        }

        _ = try await a.join(recoveryKey: secret)

        #expect(a.records.all.first?.rejoin == nil)
        #expect(try Self.storeKey(fake, roamingID, epoch: 2, openedBy: a) == sent[2])
        #expect(try Self.storeKey(fake, roamingID, epoch: 2, openedBy: behind) == sent[2])
        _ = try await a.checkpoint("box")
        #expect(Self.epochs(fake, roamingID) == [2, 3])
    }

    // The keys of the epochs a Mac sent a machine in: its own keys of the epochs the store has.
    static func sent(_ fake: FakeS3, _ mac: Mac, _ id: VirtualMachineID, _ roamingID: String) throws -> [UInt64: Data] {
        let local = try #require(mac.library.machine(id)?.keys?.epochs)
        let stored = Set(epochs(fake, roamingID))
        return local.filter { stored.contains($0.key) }
    }

    // The epochs whose key protector the store has for a machine.
    static func contents(_ fake: FakeS3) -> [String: Data] {
        Dictionary(uniqueKeysWithValues: fake.keys.compactMap { key in fake.object(at: key).map { (key, $0) } })
    }

    static func restore(_ contents: [String: Data], in fake: FakeS3) {
        for key in fake.keys where contents[key] == nil {
            fake.delete(at: key)
        }
        for (key, data) in contents {
            fake.put(data, at: key)
        }
    }

    static func epochs(_ fake: FakeS3, _ roamingID: String) -> [UInt64] {
        fake.keys.compactMap { key in
            RoamingObjectKey.keyProtectorPlace(String(key.dropFirst(RoamingTests.prefix.count + 1)))
                .flatMap { $0.roamingID == roamingID ? $0.epoch : nil }
        }.sorted()
    }

    static func keyProtector(_ fake: FakeS3, _ roamingID: String, epoch: UInt64) throws -> RoamingKeyProtector {
        let key = RoamingTests.key(RoamingObjectKey.keyProtector(roamingID, epoch: epoch))
        return try RoamingKeyProtector(json: try #require(fake.object(at: key)))
    }

    // The key of an epoch as `mac` opens it, once the store's chain accepts its key protector.
    static func storeKey(_ fake: FakeS3, _ roamingID: String, epoch: UInt64, openedBy mac: Mac) throws -> Data {
        let protector = try keyProtector(fake, roamingID, epoch: epoch)
        try protector.accept(in: RoamingTests.chain(fake), at: roamingID, epoch: epoch)
        let keys = try mac.device
        return try protector.key(kid: keys.recipient.kid, key: keys.agreementKey)
    }

    // A copy that read the pointer another Mac forced is a fork: its own older pointer put back takes nothing from the
    // machine's Mac (ADR-0260 point 6).
    @Test func aForkDoesntAnswerARollbackToItsOwnOlderPointer() async throws {
        let a = Mac("Studio")
        let b = Mac("Air")
        let fake = try await Self.store(a, b)
        Self.linux("box", on: a, chunks: [1])
        let roamingID = try await a.enable("box").roamingID
        await a.roaming.historiesEnded()
        let own = try #require(fake.object(at: Self.pointerKey(roamingID)))
        _ = try await b.moveHere(roamingID, force: RoamingPointer.Force(mac: try a.me, sequence: 1))
        let movedAway = RoamingProblem.movedAway(store: "home", machine: "box", to: "Air")
        #expect(await Self.problem { try await a.checkpoint("box") } == movedAway)
        fake.put(own, at: Self.pointerKey(roamingID))

        let refused = await Self.problem { try await a.checkpoint("box") }

        #expect(refused == movedAway)
        #expect(try Self.pointer(fake, roamingID).sequence == 1, "left for the machine's Mac to answer")
        #expect(try await a.status().map(\.place) == [.fork])
    }

    @Test func aMoveRefusesAPointerPutBackBelowACheckpoint() async throws {
        let a = Mac("Studio")
        let b = Mac("Air")
        let fake = try await Self.store(a, b)
        Self.linux("box", on: a, chunks: [1])
        let roamingID = try await a.enable("box").roamingID
        _ = try await a.park("box")
        let parked = try #require(fake.object(at: Self.pointerKey(roamingID)))
        _ = try await b.moveHere(roamingID)
        _ = try await b.checkpoint("box")
        _ = try await b.park("box")
        fake.put(parked, at: Self.pointerKey(roamingID))

        let refused = await Self.problem { try await a.moveHere(roamingID) }

        guard case .rollbackRefused(_, "box", let held, 3) = refused else {
            Issue.record("\(String(describing: refused))")
            return
        }
        #expect([5, 6].contains(held))
        #expect(a.securityEvents == [.pointerRollback])
    }

    // MARK: - Park

    @Test func aParkInterruptedAtItsCheckpointGoesOn() async throws {
        let a = Mac("Studio")
        let fake = try await Self.store(a)
        let id = Self.linux("box", on: a, chunks: [1])
        let roamingID = try await a.enable("box").roamingID
        await a.roaming.historiesEnded()
        a.library.change(id) { $0.disks["disk.img"] = Self.disk([2]) }
        fake.failNext(Array(repeating: .status(503), count: 4), method: "PUT", at: try Self.chunkKey(a, id, fill: 2))

        let stopped = await Self.problem { try await a.park("box") }
        guard case .storeUnavailable = stopped else {
            Issue.record("\(String(describing: stopped))")
            return
        }
        let aMac = try a.me
        #expect(try Self.pointer(fake, roamingID).mac == aMac)
        #expect(a.library.openCheckpoints == 0)

        let parked = try await a.park("box")

        #expect(parked.place == .parked && a.library.machine(id)?.keys == nil)
    }

    @Test func aParkWhosePointerAnswerWasLostEndsAtTheNextAttempt() async throws {
        let a = Mac("Studio")
        let fake = try await Self.store(a)
        let id = Self.linux("box", on: a, chunks: [1])
        let roamingID = try await a.enable("box").roamingID
        let key = Self.pointerKey(roamingID)
        // The park's checkpoint writes the pointer first; the park's own write lands and its answers are lost.
        fake.before("PUT", at: key) {
            fake.before("PUT", at: key) {
                fake.failNext(
                    [.lostAnswer(committed: true)] + Array(repeating: .lostAnswer(committed: false), count: 3),
                    method: "PUT", at: key)
            }
        }

        let unresolved = await Self.problem { try await a.park("box") }
        #expect(unresolved == .writeUnresolved(store: "home", machine: "box"))
        #expect(try Self.pointer(fake, roamingID).mac == nil)
        #expect(a.library.machine(id)?.keys != nil)

        let parked = try await a.park("box")

        #expect(parked.place == .parked && parked.sequence == 3 && a.library.machine(id)?.keys == nil)
    }

    @Test func aRunningMachineIsntParked() async throws {
        let a = Mac("Studio")
        _ = try await Self.store(a)
        let id = Self.linux("box", on: a, chunks: [1])
        _ = try await a.enable("box")
        a.library.change(id) { $0.isRunning = true }

        await #expect(throws: ServiceError.self) { try await a.park("box") }
    }

    // The park of a machine that didn't run since its last checkpoint takes that checkpoint's chunks and reads no disk
    // (ADR-0260 point 18).
    @Test func aParkAfterACheckpointReadsNoDisk() async throws {
        let a = Mac("Studio")
        let b = Mac("Air")
        _ = try await Self.store(a, b)
        let id = Self.linux("box", on: a, chunks: [1, nil, 0, 2])
        let roamingID = try await a.enable("box").roamingID
        let read = a.library.diskReads

        _ = try await a.park("box")

        #expect(a.library.diskReads == read && a.library.unreadCheckpoints == 1)
        _ = try await b.moveHere(roamingID)
        #expect(b.library.machine(id)?.disks["disk.img"]?.bytes == Self.disk([1, nil, 0, 2]).bytes)
    }

    // A run's writes that a power loss kept while it took back the disks' times: the mark, on permanent storage before
    // the run, has the next checkpoint read the disks.
    @Test func theMarkOfARunHasTheNextCheckpointReadTheDisksWhateverTheirStamps() async throws {
        let a = Mac("Studio")
        let b = Mac("Air")
        _ = try await Self.store(a, b)
        let id = Self.linux("box", on: a, chunks: [1, 2])
        let roamingID = try await a.enable("box").roamingID
        let stamp = try #require(a.library.machine(id)).stamp
        try await a.library.noteRun(id)
        a.library.change(id) { $0.disks["disk.img"] = Self.disk([1, 3]) }
        a.library.change(id) { $0.stamp = stamp }
        let read = a.library.diskReads

        _ = try await a.park("box")

        #expect(a.library.diskReads > read)
        _ = try await b.moveHere(roamingID)
        #expect(b.library.machine(id)?.disks["disk.img"]?.bytes == Self.disk([1, 3]).bytes)
    }

    // MARK: - Epochs

    // The roster that removes a Mac records its pointer, which a forced move then takes from it (ADR-0260 point 7).
    @Test func aForcedMoveTakesTheMachineFromARemovedMac() async throws {
        let a = Mac("Studio")
        let b = Mac("Air")
        let fake = try await Self.store(a, b)
        _ = Self.linux("box", on: b, chunks: [1])
        let roamingID = try await b.enable("box").roamingID
        await b.roaming.historiesEnded()
        let written = try #require(fake.object(at: Self.pointerKey(roamingID)))
        let bMac = try b.me

        let change = try await a.remove(b)

        let removal = try Roster(json: #require(fake.object(at: RoamingTests.key("rosters/\(change.roster).json"))))
        let machine = try #require(removal.removed?.machines.first { $0.roamingID == roamingID })
        #expect(machine.pointer == .init(sequence: 1, sha256: try SignedRoamingPointer(json: written).sha256))
        #expect(try machine.manifest == Self.pointer(fake, roamingID).manifest)
        #expect(machine.keyProtectors.count == 1)
        let moved = try await a.moveHere(roamingID, force: RoamingPointer.Force(mac: bMac, sequence: 1))
        #expect(moved.place == .thisMac && moved.sequence == 2)
    }

    @Test func aCheckpointAfterARemovalStartsANewEpoch() async throws {
        let a = Mac("Studio")
        let b = Mac("Air")
        let fake = try await Self.store(a, b)
        let id = Self.linux("box", on: a, chunks: [1])
        let roamingID = try await a.enable("box").roamingID
        await a.roaming.historiesEnded()
        _ = try await a.remove(b)

        _ = try await a.checkpoint("box")

        #expect(fake.object(at: RoamingTests.key(RoamingObjectKey.keyProtector(roamingID, epoch: 3))) != nil)
        #expect(a.library.machine(id)?.keys?.epochs.keys.sorted() == [1, 2, 3])
        #expect(a.library.machine(id)?.index?.epoch == 3)
        let recovery = try RoamingTests.chain(fake).newest.recovery.recipient().kid
        #expect(a.library.machine(id)?.recipients == [try a.device.recipient.kid, recovery])
    }

    // Studio removes Air while its own checkpoint reads box's key protectors, or seals box's epoch again for Mini, whose
    // approval stopped before it did: the checkpoint takes an epoch that Air doesn't open, since Studio holds the roster
    // without it by then (ADR-0260 point 15).
    @Test(arguments: ["GET", "PUT"])
    func aCheckpointTakesNoEpochOfAMacThisOneRemovedMeanwhile(before method: String) async throws {
        let (a, b) = (Mac("Studio"), Mac("Air"))
        let fake = try await Self.store(a, b)
        let id = Self.linux("box", on: a, chunks: [1])
        let roamingID = try await a.enable("box").roamingID
        await a.roaming.historiesEnded()
        let protector = RoamingTests.key(RoamingObjectKey.keyProtector(roamingID, epoch: 2))
        let sealed = try #require(fake.object(at: protector))
        try await RoamingTests.joined(Mac("Mini"), fake, approvedBy: b)
        fake.put(sealed, at: protector)
        _ = try await a.devices()
        let me = try a.me
        let before = a.records.all
        _ = try await a.remove(b)
        let removed = a.records.all
        let key = RoamingTests.key(RoamingObjectKey.roster(4))
        let roster = try #require(fake.object(at: key))
        fake.delete(at: key)
        try a.records.save(before, device: me)
        fake.before(method, at: protector) {
            fake.put(roster, at: key)
            try? a.records.save(removed, device: me)
        }

        _ = try await a.checkpoint("box")

        #expect(a.library.machine(id)?.index?.epoch == 3)
        let recipients = try Self.keyProtector(fake, roamingID, epoch: 3).recipients
        #expect(!recipients.contains(try b.device.recipient.kid))
    }

    // Air removes Studio and lets Mini in while Studio's checkpoint reads box's key protectors. Studio reads the rosters
    // again and stops there: it starts no epoch, and its copy's keys stay sealed to it (ADR-0260 points 7 and 15).
    @Test func aSendStopsAtARosterThatLeavesThisMacOut() async throws {
        let a = Mac("Studio")
        let b = Mac("Air")
        let fake = try await Self.store(a, b)
        let id = Self.linux("box", on: a, chunks: [1])
        let roamingID = try await a.enable("box").roamingID
        await a.roaming.historiesEnded()
        let before = Self.contents(fake)
        _ = try await b.remove(a)
        try await RoamingTests.joined(Mac("Mini"), fake, approvedBy: b)
        let after = Self.contents(fake)
        Self.restore(before, in: fake)
        fake.before("GET", at: RoamingTests.key(RoamingObjectKey.keyProtector(roamingID, epoch: 2))) {
            Self.restore(after, in: fake)
        }

        let problem = await Self.problem { try await a.checkpoint("box") }

        #expect(problem == .deviceNotApproved(store: "home"))
        #expect(Self.epochs(fake, roamingID) == [2])
        #expect(a.library.machine(id)?.recipients.contains(try a.device.recipient.kid) == true)
    }

    // Air let Mini in, and its seal of box's epoch for Mini stopped: Studio's checkpoint seals the epoch again for the
    // newest roster, which Mini opens, rather than send every disk whole in a new one (ADR-0260 point 15).
    @Test func aCheckpointAfterAnApprovalWhoseSealStoppedSealsTheEpochForTheNewMac() async throws {
        let a = Mac("Studio")
        let b = Mac("Air")
        let mini = Mac("Mini")
        let fake = try await Self.store(a, b)
        let id = Self.linux("box", on: a, chunks: [1])
        let roamingID = try await a.enable("box").roamingID
        await a.roaming.historiesEnded()
        _ = try await mini.add(fake)
        _ = try await mini.join()
        fake.failNext(
            [.status(403)], method: "PUT", at: RoamingTests.key(RoamingObjectKey.keyProtector(roamingID, epoch: 2)))
        await #expect(throws: ServiceError.self) { try await b.approve(mini) }
        #expect(try RoamingTests.chain(fake).newest.mac(mini.me) != nil)
        a.library.change(id) { $0.disks["disk.img"] = Self.disk([2]) }

        _ = try await a.checkpoint("box")

        #expect(a.library.machine(id)?.index?.epoch == 2)
        #expect(Self.epochs(fake, roamingID) == [2])
        let key = try #require(a.library.machine(id)?.keys?.epochs[2])
        #expect(try Self.storeKey(fake, roamingID, epoch: 2, openedBy: mini) == key)
    }

    // Something put at the next epoch's key protector since the listing that doesn't verify is replaced, with If-Match
    // (ADR-0260 point 14).
    @Test func aKeyProtectorThatDoesntVerifyGivesWayToTheNextEpochs() async throws {
        let a = Mac("Studio")
        let b = Mac("Air")
        let fake = try await Self.store(a, b)
        let id = Self.linux("box", on: a, chunks: [1])
        let roamingID = try await a.enable("box").roamingID
        await a.roaming.historiesEnded()
        _ = try await a.remove(b)
        let next = RoamingTests.key(RoamingObjectKey.keyProtector(roamingID, epoch: 3))
        fake.interfere(before: "PUT", at: next, .put(Data("{}".utf8)))

        let saved = try await a.checkpoint("box")

        #expect(saved.sequence == 2 && a.library.machine(id)?.index?.epoch == 3)
        let protector = try RoamingKeyProtector(json: #require(fake.object(at: next)))
        #expect(protector.signer == (try a.me))
        let puts = fake.requests.filter { $0.method == "PUT" && $0.path.hasSuffix("/keys/3.json") }
        #expect(puts.last?.headers["if-match"] != nil)
    }

    // Anyone with the store's credential signs a key protector for any roster: one still past the newest once the
    // rosters are read again gives way as one that doesn't verify (ADR-0260 point 14).
    @Test func aKeyProtectorSealedForARosterNoMacMadeGivesWay() async throws {
        let a = Mac("Studio")
        let b = Mac("Air")
        let fake = try await Self.store(a, b)
        let id = Self.linux("box", on: a, chunks: [1])
        let roamingID = try await a.enable("box").roamingID
        await a.roaming.historiesEnded()
        _ = try await a.remove(b)
        let outsider = Mac("Outsider")
        let newest = try RoamingTests.chain(fake).newest
        let claimed = try Roster.sign(
            Roster.Content(
                store: newest.store, number: 99, previous: newest.sha256, recovery: newest.recovery,
                macs: [try RoamingMac(outsider.device, approvedBy: nil)], names: [:]),
            by: [try outsider.device.signingKey])
        let next = RoamingTests.key(RoamingObjectKey.keyProtector(roamingID, epoch: 3))
        let sealed = try RoamingKeyProtector.seal(
            MachineKey.make(), roamingID: roamingID, epoch: 3, began: 99, for: claimed,
            signedBy: RoamingSigner(outsider.device))
        fake.interfere(before: "PUT", at: next, .put(sealed.bytes))

        let saved = try await a.checkpoint("box")

        #expect(saved.sequence == 2 && a.library.machine(id)?.index?.epoch == 3)
        #expect(try RoamingKeyProtector(json: #require(fake.object(at: next))).signer == (try a.me))
    }

    // A newer build's key protector stays where it is, and this build waits for an update (ADR-0260 point 14).
    @Test func aKeyProtectorOfANewerBuildStays() async throws {
        let a = Mac("Studio")
        let b = Mac("Air")
        let fake = try await Self.store(a, b)
        Self.linux("box", on: a, chunks: [1])
        let roamingID = try await a.enable("box").roamingID
        await a.roaming.historiesEnded()
        _ = try await a.remove(b)
        let payload = try JSONSerialization.data(withJSONObject: [
            "format": 2, "roamingID": roamingID, "epoch": 3, "sealed": "another way",
        ])
        let signing = try a.device.signingKey
        let jwk = JWK(signing.publicKey)
        let newer = try JWS.sign(payload, header: JOSEHeader(kid: jwk.thumbprint, jwk: jwk), with: signing).encoded()
        let next = RoamingTests.key(RoamingObjectKey.keyProtector(roamingID, epoch: 3))
        fake.put(newer, at: next)

        let refused = await Self.problem { try await a.checkpoint("box") }

        #expect(refused == .keyProtectorTooNew(store: "home", machine: "box"))
        #expect(fake.object(at: next) == newer)
    }

    // A disk growth or a revert changes the disks as a run does, and a fork's is refused as its start is (ADR-0260
    // point 12).
    @Test func aForkNotesNoRunOfItsDisks() async throws {
        let a = Mac("Studio")
        let b = Mac("Air")
        _ = try await Self.store(a, b)
        let id = Self.linux("box", on: a, chunks: [1])
        let roamingID = try await a.enable("box").roamingID
        await a.roaming.historiesEnded()
        _ = try await b.moveHere(roamingID, force: RoamingPointer.Force(mac: try a.me, sequence: 1))
        _ = await Self.problem { try await a.checkpoint("box") }
        let configuration = try #require(a.library.machine(id)?.configuration)

        await #expect(throws: ServiceError.roaming(.movedAway(store: "home", machine: "box", to: nil))) {
            try await a.roaming.noteRun(of: configuration)
        }
        #expect(a.library.machine(id)?.ranSinceIndex == false)
    }

    // A roster that doesn't verify, or a newest one gone, leaves machines to go on under the chain this Mac verified
    // (ADR-0260 point 7).
    @Test func aMachineGoesOnPastARosterThatDoesntVerifyOrWent() async throws {
        let a = Mac("Studio")
        let b = Mac("Air")
        let fake = try await Self.store(a, b)
        let id = Self.linux("box", on: a, chunks: [1])
        _ = try await a.enable("box")
        await a.roaming.historiesEnded()
        let newest = try RoamingTests.chain(fake).newest
        let forged = try Roster.sign(
            Roster.Content(
                store: newest.store, number: 3, previous: newest.sha256,
                recovery: RecoveryRecipient(try #require(RecoveryKey(RecoveryKey.makeSecret()))), macs: [], names: [:]),
            by: [P256.Signing.PrivateKey()])
        fake.put(forged.bytes, at: RoamingTests.key("rosters/3.json"))
        a.library.change(id) { $0.disks["disk.img"] = Self.disk([2]) }

        #expect(try await a.checkpoint("box").sequence == 2)

        for number in [3, 2] {
            fake.delete(at: RoamingTests.key("rosters/\(number).json"))
        }
        await a.roaming.historiesEnded()
        #expect(try await a.park("box").sequence == 4)
        #expect(a.securityEvents == [.rosterUnverified, .rosterRollback])
    }

    // Once out of the roster a Mac can't park: it removes itself only with nothing here (ADR-0260 point 7).
    @Test func aMacWithAMachineHereDoesntRemoveItself() async throws {
        let a = Mac("Studio")
        let b = Mac("Air")
        _ = try await Self.store(a, b)
        Self.linux("box", on: a, chunks: [1])
        _ = try await a.enable("box")

        await #expect(
            throws: ServiceError.roaming(
                .machinesFirst(store: "home", RoamingMachinesFirst(change: .removeThisMac, here: ["box"])))
        ) {
            try await a.remove(a)
        }
        _ = try await a.park("box")
        #expect(try await a.remove(a).roster == 3)
    }

    // A parked copy's snapshots are sealed with the epoch they were taken in, which history keeps (ADR-0260 point 10).
    @Test func historyKeepsTheKeyOfAnEpochNoKeptCheckpointUses() async throws {
        let a = Mac("Studio", keptCheckpoints: 2)
        let b = Mac("Air")
        let fake = try await Self.store(a, b)
        let id = Self.linux("box", on: a, chunks: [1])
        let roamingID = try await a.enable("box").roamingID
        _ = try await a.remove(b)
        for fill: UInt8 in [2, 3, 4] {
            await a.roaming.historiesEnded()
            a.library.change(id) { $0.disks["disk.img"] = Self.disk([fill]) }
            _ = try await a.checkpoint("box")
        }
        await a.roaming.historiesEnded()

        #expect(Self.objects(fake, "manifests").count == 2)
        #expect(fake.object(at: RoamingTests.key(RoamingObjectKey.keyProtector(roamingID, epoch: 2))) != nil)
    }

    // MARK: - History

    @Test func historyKeepsTheNewestCheckpointsAndWhatTheyName() async throws {
        let a = Mac("Studio", keptCheckpoints: 2)
        let fake = try await Self.store(a)
        let id = Self.linux("box", on: a, chunks: [1, 5])
        let roamingID = try await a.enable("box").roamingID
        for fill: UInt8 in [2, 3, 4] {
            await a.roaming.historiesEnded()
            a.library.change(id) { $0.disks["disk.img"] = Self.disk([fill, 5]) }
            _ = try await a.checkpoint("box")
        }
        await a.roaming.historiesEnded()

        #expect(Self.objects(fake, "manifests").count == 2)
        #expect(Self.objects(fake, "chunks").count == 3)
        #expect(Self.objects(fake, "files").count == 4)
        #expect(Self.objects(fake, "keys").count == 1)
        #expect(try Self.pointer(fake, roamingID).sequence == 4)
    }

    @Test func historyStopsOnceThePointerIsntThisMacsLastWrite() async throws {
        let a = Mac("Studio", keptCheckpoints: 2)
        let fake = try await Self.store(a)
        let id = Self.linux("box", on: a, chunks: [1])
        let roamingID = try await a.enable("box").roamingID
        a.library.change(id) { $0.disks["disk.img"] = Self.disk([2]) }
        _ = try await a.checkpoint("box")
        await a.roaming.historiesEnded()
        let second = try Self.pointer(fake, roamingID)
        let secondBytes = try #require(fake.object(at: Self.pointerKey(roamingID)))
        a.library.change(id) { $0.disks["disk.img"] = Self.disk([3]) }
        // The history job reads the manifest before the newest, then the pointer, which another write replaced.
        fake.before("GET", at: RoamingTests.key(RoamingObjectKey.manifest(roamingID, second.manifest))) {
            fake.put(secondBytes, at: Self.pointerKey(roamingID))
        }
        let before = fake.requests.count

        _ = try await a.checkpoint("box")
        await a.roaming.historiesEnded()

        #expect(fake.requests.dropFirst(before).filter { $0.method == "DELETE" }.isEmpty)
        #expect(Self.objects(fake, "manifests").count == 3)
    }

    @Test func aMacThatSleptPastItsWindowReadsThePointerAgainAndStops() async throws {
        let a = Mac("Studio", keptCheckpoints: 1)
        let fake = try await Self.store(a)
        let id = Self.linux("box", on: a, chunks: [1, 2, 3])
        let roamingID = try await a.enable("box").roamingID
        await a.roaming.historiesEnded()
        let firstBytes = try #require(fake.object(at: Self.pointerKey(roamingID)))
        let doomed = try #require(Self.objects(fake, "manifests").first)
        a.library.change(id) { $0.disks["disk.img"] = Self.disk([4, 5, 6]) }
        // The first DELETE is answered, then the Mac sleeps past its window while another pointer lands.
        fake.before("DELETE", at: doomed) {
            a.clock.advance(by: .seconds(61))
            fake.put(firstBytes, at: Self.pointerKey(roamingID))
        }
        let before = fake.requests.count

        _ = try await a.checkpoint("box")
        await a.roaming.historiesEnded()

        #expect(fake.requests.dropFirst(before).filter { $0.method == "DELETE" }.count == 1)
        #expect(fake.object(at: doomed) == nil)
        #expect(Self.objects(fake, "chunks").count == 6)
    }

    @Test func aForcedMoveHeadsWhatItFoundExistingOnceTheOtherMacsHistoryCanNoLongerDelete() async throws {
        let a = Mac("Studio")
        let b = Mac("Air")
        let fake = try await Self.store(a, b)
        let id = Self.linux("box", on: a, chunks: [1])
        let roamingID = try await a.enable("box").roamingID
        let one = try Self.chunkKey(a, id, fill: 1)
        a.library.change(id) { $0.disks["disk.img"] = Self.disk([2]) }
        _ = try await a.checkpoint("box")
        await a.roaming.historiesEnded()
        _ = try await b.moveHere(roamingID, force: RoamingPointer.Force(mac: try a.me, sequence: 2))
        b.library.change(id) { $0.disks["disk.img"] = Self.disk([1]) }

        let checkpoint = Task { try await b.checkpoint("box") }
        let sleeping = await b.clock.untilSleepers(1)
        #expect(sleeping)
        // The Mac that lost the machine deletes what its history found unnamed, after the forced move.
        fake.delete(at: one)
        b.clock.advance(by: .seconds(120))
        let saved = try await checkpoint.value

        #expect(saved.sequence == 4)
        #expect(fake.object(at: one) != nil)
    }

    // The key of a chunk of `fill` bytes under the newest epoch of the machine's local keys.
    static func chunkKey(_ mac: Mac, _ id: VirtualMachineID, fill: UInt8) throws -> String {
        let roamingID = try #require(mac.library.machine(id)?.configuration.roaming?.roamingID)
        return RoamingTests.key(RoamingObjectKey.chunk(roamingID, try chunkID(mac, id, fill: fill)))
    }

    static func chunkID(_ mac: Mac, _ id: VirtualMachineID, fill: UInt8) throws -> ChunkID {
        let keys = try #require(mac.library.machine(id)?.keys)
        let newest = try #require(keys.epochs[keys.epochs.keys.max() ?? 1])
        return try #require(MachineKey(newest)).chunkID(of: Data(repeating: fill, count: chunk))
    }
}

extension RoamingTests.Mac {
    var me: String {
        get throws { try device.deviceID.hexText }
    }

    func machine(_ request: RoamingRequest) async throws -> RoamingMachineStatus {
        let reply = try await roaming.roaming(request)
        guard case .machine(let status) = reply else { throw RoamingTests.Unexpected(reply) }
        return status
    }

    func enable(_ machine: String) async throws -> RoamingMachineStatus {
        try await self.machine(.enable(machine: machine, store: "home"))
    }

    func checkpoint(_ machine: String) async throws -> RoamingMachineStatus {
        try await self.machine(.checkpoint(machine: machine))
    }

    func park(_ machine: String) async throws -> RoamingMachineStatus {
        try await self.machine(.park(machine: machine))
    }

    func moveHere(_ machine: String, force: RoamingPointer.Force? = nil) async throws -> RoamingMachineStatus {
        try await self.machine(.moveHere(machine: machine, name: nil, volume: nil, force: force))
    }

    func prefetch(_ machine: String) async throws -> RoamingMachineStatus {
        try await self.machine(.prefetch(machine: machine))
    }

    func status() async throws -> [RoamingMachineStatus] {
        let reply = try await roaming.roaming(.status(machine: nil))
        guard case .machines(let statuses) = reply else { throw RoamingTests.Unexpected(reply) }
        return statuses
    }

    func record(_ roamingID: String) -> RoamingMachineState? {
        records.all.flatMap(\.machines).first { $0.roamingID == roamingID }
    }
}
