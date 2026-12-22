import Foundation
import OSMatesDomain
import OSMatesExpectations
import OSMatesTesting
import Testing

@testable import OSMatesApplication

// A roaming machine's worker on the engine asks osmatesd for the marks its run goes on from, and a snapshot takes the
// run's marks once its clones are made (ADR-0260 point 18).
extension VirtualMachineRunnerTests {
    // The machine the runner is for, on the engine.
    var engineSpec: VirtualMachineSpec {
        VirtualMachineSpec(
            id: spec.id, name: "deb", cpuCount: 2, memorySize: 2 << 30,
            boot: .firmware(
                FirmwareBoot(
                    code: URL(filePath: "/deb/firmware.fd"), variables: URL(filePath: "/deb/nvram.bin"),
                    processor: .standard)),
            disks: [DiskSpec(image: URL(filePath: "/deb/disk.img"))])
    }

    static let tracking = DiskChangeTracking(
        bundle: URL(filePath: "/deb"),
        changes: DiskChanges(id: UUID(), chunkSize: RoamingManifest.chunkSize, sizes: [("disk.img", 8 << 30)]))

    func marksRun(_ spec: VirtualMachineSpec) async throws -> (
        runner: VirtualMachineRunner, coordinator: FakeWorkerCoordinator, machine: FakeMachine, run: Task<Void, Never>
    ) {
        let coordinator = FakeWorkerCoordinator(assignment: MachineAssignment(spec: spec))
        coordinator.handedChanges.withLock { $0[spec.id] = Self.tracking }
        let runner = makeRunner(coordinator)
        let made = engine.machines.count
        let run = Task { await runner.run(MachineAssignment(spec: spec)) }
        try await eventually { coordinator.reportedStates == [.running] }
        return (runner, coordinator, try #require(engine.machines.dropFirst(made).first), run)
    }

    @Test(arguments: [false, true]) func onlyARunOnTheEngineGetsTheMarks(onTheEngine: Bool) async throws {
        let (_, coordinator, machine, run) = try await marksRun(onTheEngine ? engineSpec : spec)

        #expect(engine.changesOfRuns == [onTheEngine ? Self.tracking : nil])
        #expect(coordinator.diskChangeAsks.withLock { $0 } == (onTheEngine ? 1 : 0))
        machine.finish(with: .stopped)
        await run.value
    }

    @Test func aSnapshotTakesTheMarksOnceItsClonesAreMade() async throws {
        let (runner, _, machine, run) = try await marksRun(engineSpec)
        let marks = Self.tracking.changes
        machine.setDiskChanges(marks)

        let taken = try await runner.snapshot(
            into: FileManager.default.temporaryDirectory.appending(path: "osmates-marks-\(UUID().uuidString)"),
            includingMemory: false)

        #expect(taken.changes == marks)
        #expect(machine.diskChangesCopied == [1])
        machine.finish(with: .stopped)
        await run.value
    }
}
