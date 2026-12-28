import Foundation
import OSMatesApplication
import OSMatesDomain
import OSMatesTesting
import Testing

// ADR-0296: an Android run has its camera's device only when it started with the camera on, and saved memory restores
// with the devices its run had, whatever the setting says now.
@Suite(.timeLimit(.minutes(1))) struct VirtualMachineSupervisorAndroidCameraTests {
    let world = UpdateWorld()

    func phone(_ name: String = "phone", camera: Bool = false) async throws -> MachineConfiguration {
        var machine = try await world.supervisor.createMachine(
            MachineRequest(name: name, image: "debian-13", cpuCount: 2, memorySize: 2 << 30, diskSize: 8 << 30))
        machine.operatingSystem = .android
        machine.processor = .standard
        machine.clipboard = .off
        machine.camera = camera ? CameraSettings(on: true) : nil
        try await world.store.update(machine)
        _ = try await world.supervisor.change(.snapshotPolicy(SnapshotPolicyEdit(.none)), of: name)
        return machine
    }

    func start(_ machine: MachineConfiguration, worker: Int32 = 7) async throws -> MachineAssignment {
        _ = try await world.supervisor.startMachine(named: machine.name)
        return try await checkIn(machine, worker: worker)
    }

    func checkIn(_ machine: MachineConfiguration, worker: Int32) async throws -> MachineAssignment {
        let assignment = try await world.supervisor.checkIn(machine.id, worker: worker, control: FakeMachineControl())
        try await world.supervisor.report(.running, detail: nil, for: machine.id)
        return assignment
    }

    @Test(arguments: [true, false]) func aColdStartGoesByTheSetting(on: Bool) async throws {
        let assignment = try await start(phone(camera: on))
        #expect(assignment.spec.hasAndroidCamera == on)
    }

    @Test(arguments: [true, false]) func aResumeHasTheDeviceItsRunHad(had: Bool) async throws {
        let machine = try await phone(camera: !had)
        var saved = UpdateWorld.suspension
        saved.cameraDevice = had ? true : nil
        await world.store.suspend(machine.id, saved)

        let resumed = try await start(machine)

        #expect(resumed.spec.savedState == .suspension && resumed.spec.camera?.on == !had)
        #expect(resumed.spec.hasAndroidCamera == had)
    }

    @Test(arguments: [true, false]) func aRevertHasTheDeviceItsSnapshotsRunHad(had: Bool) async throws {
        let machine = try await phone(camera: had)
        _ = try await start(machine)
        _ = try await world.supervisor.change(.camera(!had), of: "phone")
        let memory = try await world.supervisor.createSnapshot(of: "phone", named: "memory", includingMemory: true)
        let disk = try await world.supervisor.createSnapshot(of: "phone", named: "disk", includingMemory: false)
        #expect(memory.cameraDevice == (had ? true : nil) && disk.cameraDevice == nil)

        try await world.supervisor.report(.stopped, detail: nil, for: machine.id)
        _ = try await world.supervisor.revert("phone", to: "memory")
        let reverted = try await checkIn(machine, worker: 8)

        #expect(reverted.spec.savedState != nil && reverted.spec.hasAndroidCamera == had)
    }
}
