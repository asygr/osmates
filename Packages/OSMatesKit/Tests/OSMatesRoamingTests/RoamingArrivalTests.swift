import CryptoKit
import Foundation
import OSMatesDomain
import OSMatesExpectations
import OSMatesTesting
import Synchronization
import Testing

@testable import OSMatesApplication
@testable import OSMatesImages

// A Mac takes a machine of the store both use at another Mac's word: only from one a person let send them, and only
// what that Mac parked itself (ADR-0272 point 6). `air` is asked, `studio` had the machine.
@Suite(.timeLimit(.minutes(2))) final class RoamingArrivalTests {
    typealias Place = RoamingLibraryTests.Place

    let library: RoamingLibraryTests

    init() throws { library = try RoamingLibraryTests() }

    // The Mac that is asked, with its jobs, and who it told a person of.
    struct Asked {
        let place: Place
        let jobs: JobQueue
        let machines: DeviceMachines
        let told = Locked<[(id: VirtualMachineID, name: String, mac: String)]>([])

        init(_ place: Place, moves: MachineMoves? = nil) {
            self.place = place
            jobs = JobQueue(
                service: place.supervisor, output: FakeJobOutputStore(), host: FakeHostFileSystem(),
                roaming: place.roaming, moves: moves)
            machines = DeviceMachines(
                service: place.supervisor, jobs: jobs, audit: FakeAuditService(), host: .fake, roaming: place.roaming,
                moves: moves, refusalWait: .zero
            ) { [told] id, name, mac in told.withLock { $0.append((id, name, mac)) } }
        }

        func take(_ arrival: MachineArrival, from device: PairedDevice) async throws -> ServedJob {
            let answer = try await machines.perform(
                .receive(machine: arrival.machine, store: arrival.store, volume: nil), by: device)
            guard case .job(let job) = answer else { throw ServiceError.invalidInput("another answer") }
            return job
        }

        func ended(_ job: JobID) async throws -> JobStatus {
            while true {
                let status = try await jobs.job(job, waiting: .seconds(5))
                if status.state.isFinal { return status }
            }
        }

        func refusal(_ arrival: MachineArrival, from device: PairedDevice) async -> ServedProblem.Code? {
            await #expect(throws: ServedProblem.self) { try await take(arrival, from: device) }?.code
        }
    }

    static func mac(_ name: String, sendsAs: String?) -> PairedDevice {
        let key = DeviceTLSKey(P256.Signing.PrivateKey().publicKey)
        var device = PairedDevice(
            id: key.id, name: name, kind: .mac, fingerprint: key.fingerprint,
            keys: PairedDeviceKeys(answer: JWK(P256.Signing.PrivateKey().publicKey)), pairedAt: .now)
        device.sendsAs = sendsAs
        return device
    }

    // A machine on Studio that roams, and both Macs in its store.
    func pair() async throws -> (studio: Place, air: Place, machine: MachineConfiguration, arrival: MachineArrival) {
        let (studio, air) = (await library.place("Studio"), await library.place("Air"))
        _ = try await RoamingMachineTests.store(studio.mac, air.mac)
        let machine = try await library.windows("win", on: studio)
        let roamingID = try await studio.mac.enable("win").roamingID
        return (
            studio, air, machine,
            MachineArrival(machine: roamingID, store: try await studio.roaming.storeID(named: "home"))
        )
    }

    @Test func theMacThatParkedItSendsIt() async throws {
        let (studio, air, machine, arrival) = try await pair()
        _ = try await studio.mac.park("win")
        let asked = Asked(air)
        let sender = Self.mac("Studio", sendsAs: try studio.mac.me)

        let job = try await asked.take(arrival, from: sender)
        #expect(try await asked.ended(job.id).state == .succeeded)

        #expect(try await air.machine("win").roaming?.mac == (try air.mac.me))
        #expect(await asked.jobs.tracked(job.id)?.machine == machine.id, "its job names it")
        try await eventually { !asked.told.withLock { $0.isEmpty } }
        let told = asked.told.withLock { $0 }
        #expect(told.count == 1 && told.first?.id == machine.id)
        #expect(told.first?.name == "win" && told.first?.mac == "Studio")

        // Its answer was lost: it asks again. Another Mac that may send machines never had this one.
        let again = try await asked.take(arrival, from: sender)
        #expect(try await asked.ended(again.id).state == .succeeded)
        let other = Self.mac("Den", sendsAs: String(repeating: "ab", count: 32))
        #expect(await asked.refusal(arrival, from: other) == .moveUnavailable)

        // Once this Mac parked it, the order it came with is over.
        _ = try await air.mac.park("win")
        #expect(await asked.refusal(arrival, from: sender) == .moveUnavailable)
    }

    @Test func aMacNobodyLetSendIsRefused() async throws {
        let (studio, air, _, arrival) = try await pair()
        _ = try await studio.mac.park("win")
        let asked = Asked(air)
        #expect(await asked.refusal(arrival, from: Self.mac("Studio", sendsAs: nil)) == .arrivalsOff)
        #expect(await asked.jobs.trackedJobs().isEmpty)
        #expect(try await air.library.machines().isEmpty)
    }

    @Test func aMacThatDidntParkItIsRefused() async throws {
        let (studio, air, _, arrival) = try await pair()
        let asked = Asked(air)
        let me = try studio.mac.me
        #expect(await asked.refusal(arrival, from: Self.mac("Studio", sendsAs: me)) == .moveUnavailable, "on Studio")
        _ = try await studio.mac.park("win")
        for wrong in [try air.mac.me, String(repeating: "ab", count: 32)] {
            #expect(await asked.refusal(arrival, from: Self.mac("Den", sendsAs: wrong)) == .moveUnavailable)
        }
        #expect(await asked.jobs.trackedJobs().isEmpty)
        #expect(try await air.library.machines().isEmpty)
    }

    @Test func aStoreThisMacDoesntUseIsRefused() async throws {
        let (studio, air, _, arrival) = try await pair()
        _ = try await studio.mac.park("win")
        let sender = Self.mac("Studio", sendsAs: try studio.mac.me)
        let asked = Asked(air)
        var elsewhere = arrival
        elsewhere.store = "no such store"
        #expect(await asked.refusal(elsewhere, from: sender) != nil)
        var nonsense = arrival
        nonsense.machine = "../pointer"
        #expect(await asked.refusal(nonsense, from: sender) != nil)
        #expect(await asked.jobs.trackedJobs().isEmpty)
    }

    // The machine named by its ID, as a device names it.
    @Test func aParkedMachineIsTakenBack() async throws {
        let (studio, _, machine, _) = try await pair()
        _ = try await studio.mac.park("win")
        let asked = Asked(studio)
        let answer = try await asked.machines.perform(
            .takeBack(machine.id.description), by: Self.mac("Den", sendsAs: nil))
        guard case .job(let job) = answer else { throw ServiceError.invalidInput("another answer") }
        #expect(try await asked.ended(job.id).state == .succeeded)
        #expect(try await studio.machine("win").roaming?.mac == (try studio.mac.me))
        let events = try await studio.supervisor.events(after: nil, of: "win", waiting: .zero).map(\.kind)
        #expect(events.contains(.roamStarted(job: job.id)) && events.contains(.roamEnded(at: .thisMac)))
    }

    static func moves(_ place: Place, _ store: FakeMachineMoveStore, _ macs: FakeOtherMacs) -> MachineMoves {
        let roaming = place.roaming
        return MachineMoves(
            store: store, macs: macs, timing: .init(patience: .seconds(20), pause: .milliseconds(1)),
            place: { await roaming.lastKnown($0) }, storeID: { try await roaming.storeID(named: $0) })
    }

    // Parked, asked for and gone, it is one job of the machine, as the listing shows it.
    @Test func aMoveIsTheMachinesOneJob() async throws {
        let (studio, _, machine, arrival) = try await pair()
        let macs = FakeOtherMacs()
        macs.withState { $0.arrivals = [.running(nil)] }
        let asked = Asked(studio, moves: Self.moves(studio, FakeMachineMoveStore(), macs))
        let send = MachineSend(machine: machine.id.description, mac: "air", macName: "Air")
        let job = try await asked.jobs.startJob(.sendMachine(send), media: nil)
        try await eventually { macs.withState { $0.readings } > 2 }
        let listed = try await studio.supervisor.library(includingSpace: false).machines.first
        #expect(listed?.roam == job.id)
        #expect(macs.withState { $0.asked.map(\.arrival) } == [arrival])
        macs.withState { $0.arrivals = [.taken] }
        #expect(try await asked.ended(job.id).state == .succeeded)
        let events = try await studio.supervisor.events(after: nil, of: "win", waiting: .zero).map(\.kind)
        #expect(events.count { $0 == .roamStarted(job: job.id) } == 1)
        #expect(events.count { if case .roamEnded = $0 { true } else { false } } == 1)
    }

    // The next osmatesd goes on with it under the same job, and parks nothing again.
    @Test func aMoveGoesOnAsTheSameJobAfterARestart() async throws {
        let (studio, _, machine, arrival) = try await pair()
        let parked = try await studio.mac.park("win")
        let send = MachineSend(machine: machine.id.description, mac: "air", macName: "Air")
        var move = MachineMove(job: JobID(), send: send, step: .asking, createdAt: Date(timeIntervalSince1970: 1))
        (move.store, move.roamingID) = ("home", arrival.machine)
        let (store, macs) = (FakeMachineMoveStore([move]), FakeOtherMacs())
        let asked = Asked(studio, moves: Self.moves(studio, store, macs))

        await asked.jobs.resumeMoves()
        await asked.jobs.resumeMoves()

        #expect(await asked.jobs.trackedJobs().map(\.status.id) == [move.job])
        #expect(await asked.jobs.tracked(move.job)?.machine == machine.id)
        let ended = try await asked.ended(move.job)
        #expect(ended.state == .succeeded && ended.createdAt == move.createdAt)
        #expect(macs.withState { $0.asked.map(\.key) } == [move.key])
        #expect(store.moves().isEmpty)
        #expect(await studio.roaming.lastKnown("win")?.sequence == parked.sequence)
    }
}
