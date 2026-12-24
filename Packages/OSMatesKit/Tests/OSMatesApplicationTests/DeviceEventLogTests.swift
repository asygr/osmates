import CryptoKit
import Foundation
import OSMatesApplication
import OSMatesDomain
import OSMatesTesting
import Testing

// What changed, for a device that goes on where it stopped (docs/remote-protocol.md section 6).
@Suite(.timeLimit(.minutes(1))) struct DeviceEventLogTests {
    let log = DeviceEventLog(run: "a1")

    func change(_ job: JobID, _ state: JobState, _ machine: VirtualMachineID?) -> JobChange {
        var status = JobStatus(id: job, kind: .startMachine, summary: "Start", machine: "dev")
        status.state = state
        return JobChange(status, machine: machine)
    }

    @Test func aDeviceGoesOnFromItsLastEvent() async {
        let start = await log.events(after: nil, waiting: .zero)
        #expect(start.items.isEmpty && !start.isResync)
        let machine = VirtualMachineID()
        log.add(ServedEvent(.machineCreated, machine: machine))
        log.add(ServedEvent(.machineDeleted, machine: machine))
        let both = await log.events(after: start.next, waiting: .zero)
        #expect(both.items.map(\.event.kind) == [.machineCreated, .machineDeleted] && !both.isResync)
        let last = await log.events(after: both.items[0].id, waiting: .zero)
        #expect(last.items.map(\.event.kind) == [.machineDeleted] && last.next == both.next)
    }

    @Test(arguments: ["b2-1", "a1-9", "a1", "", "a1-x"]) func anUnknownEventReadsEverythingAgain(_ id: String) async {
        log.add(ServedEvent(.macChanged))
        let page = await log.events(after: id, waiting: .seconds(30))
        #expect(page.isResync && page.items.isEmpty && page.next == "a1-1")
    }

    @Test func moreThanItKeepsIsReadAgain() async {
        for _ in 0...DeviceEventLog.kept { log.add(ServedEvent(.machineCreated, machine: VirtualMachineID())) }
        #expect(await log.events(after: "a1-0", waiting: .zero).isResync)
        #expect(await log.events(after: "a1-1", waiting: .zero).items.count == DeviceEventLog.kept)
    }

    // A device that sees the Mac for the first time has nothing to read again.
    @Test func aMacThatIsAnotherThanADeviceReadIsTold() async {
        let device = DeviceTLSKey(P256.Signing.PrivateKey().publicKey).id
        func note(_ name: String) {
            log.note(
                MacDescription(
                    id: "mac", name: name,
                    host: MacOutline(
                        model: "Mac16,11", macOSVersion: "27.0", appVersion: "1", cpuCount: 10, memorySize: 24 << 30,
                        runningMacOSMachines: 0, viewsPerMachine: 4),
                    addresses: []), for: device)
        }
        note("Studio")
        note("Studio")
        #expect(await log.events(after: "a1-0", waiting: .zero).items.isEmpty)
        note("Den")
        #expect(await log.events(after: "a1-0", waiting: .zero).items.map(\.event.kind) == [.macChanged])
    }

    @Test func aReadWaitsForTheNextEvent() async {
        let log = log
        let reading = Task { await log.events(after: "a1-0", waiting: .seconds(30)) }
        await Task.yield()
        log.add(ServedEvent(.macChanged))
        #expect(await reading.value.items.map(\.id) == ["a1-1"])
        #expect(await log.events(after: "a1-1", waiting: .milliseconds(5)).items.isEmpty)
    }

    @Test func aCancelledReadEnds() async {
        let log = log
        let reading = Task { await log.events(after: "a1-0", waiting: .seconds(3600)) }
        reading.cancel()
        #expect(await reading.value.items.isEmpty)
    }

    // A step that comes many times a second is told once, its end always, and with the machine it is about.
    @Test func aJobsStepsAreToldOnceASecond() async {
        let (job, machine) = (JobID(), VirtualMachineID())
        for _ in 0..<50 { log.note(change(job, .running, machine)) }
        log.note(change(job, .succeeded, machine))
        let events = await log.events(after: "a1-0", waiting: .zero).items.map(\.event)
        #expect(events.map(\.kind) == [.jobChanged, .machineChanged, .jobChanged, .machineChanged])
        #expect(events.allSatisfy { $0.machine == machine })
        #expect(events.compactMap(\.job) == [job, job])
    }

    @Test func theLastOfManyStepsIsToldLater() async {
        let job = JobID()
        for _ in 0..<50 { log.note(change(job, .running, nil)) }
        let first = await log.events(after: "a1-0", waiting: .zero)
        #expect(first.items.map(\.event.job) == [job])
        #expect(await log.events(after: first.next, waiting: .seconds(30)).items.map(\.event.job) == [job])
    }

    // It read the machines after it was told where to go on from, so the next change is news to it.
    @Test func theSameChangeIsToldAgainAfterAStart() async {
        let event = ServedEvent(.machineChanged, machine: VirtualMachineID(), changed: [.summary])
        log.add(event)
        log.add(event)
        let start = await log.events(after: nil, waiting: .zero)
        #expect(start.next == "a1-1")
        log.add(event)
        #expect(await log.events(after: start.next, waiting: .zero).items.map(\.event) == [event])
    }

    // Its two changes are one while nobody has read the first.
    @Test func aCreationBecomesAMachine() async {
        let id = VirtualMachineID()
        func note(_ kind: VirtualMachineEvent.Kind) {
            log.note(VirtualMachineEvent(sequence: 1, machine: id, name: "dev", date: .now, kind: kind))
        }
        note(.creationStarted)
        note(.created)
        note(.snapshotsChanged)
        note(.deleted)
        let events = await log.events(after: "a1-0", waiting: .zero).items.map(\.event)
        #expect(
            events.map(\.kind) == [.creationChanged, .machineCreated, .machineChanged, .machineDeleted])
        #expect(events[0].creation == id && events[0].machine == nil)
        #expect(events[2].changed == [.snapshots])
    }
}
