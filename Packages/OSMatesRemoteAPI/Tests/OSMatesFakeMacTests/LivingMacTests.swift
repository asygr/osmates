import CryptoKit
import Foundation
import OSMatesFakeMac
import OSMatesRemoteAPI
import OSMatesRemoteProtocol
import OpenAPIRuntime
import Testing

// The fake Mac whose jobs take time, as the demo has it.
@Suite(.timeLimit(.minutes(1))) struct LivingMacTests {
    let confirmation = P256.Signing.PrivateKey()
    let mac: FakeMac
    let client: Client

    init() throws {
        var contents = FakeContents()
        contents.pace = .milliseconds(1)
        contents.settings["m1"] = FakeContents.usualSettings(
            name: "Debian", cpuCount: 4, memoryBytes: 8 << 30, diskBytes: 64 << 30)
        contents.catalog = [
            .init(
                id: "debian", title: "Debian 13", system: .init(.linux), kind: .init(.system), isAvailable: true,
                password: .init(.required), takesUserName: false)
        ]
        mac = try FakeMac(
            caller: Caller(id: "phone", kind: .device, confirmationKey: confirmation.publicKey), contents: contents)
        let confirmation = confirmation
        client = mac.client([
            ProblemMiddleware(),
            ConfirmationMiddleware(macID: mac.id, keyID: confirmation.publicKey.thumbprint) {
                try confirmation.signature(for: $0).rawRepresentation
            },
        ])
    }

    func key() -> String { "\"\(UUID().uuidString)\"" }

    func ended(_ id: String) async throws -> Components.Schemas.Job {
        while true {
            let job = try await client.getJob(path: .init(jobId: id)).ok.body.json
            if job.state.known != .running { return job }
            try await Task.sleep(for: .milliseconds(2))
        }
    }

    func state(_ id: String = "m1") async throws -> Components.Schemas.MachineState.Value1Payload? {
        try await client.getMachine(path: .init(machineId: id)).ok.body.json.summary.state.known
    }

    func code(_ call: () async throws -> some Sendable) async -> String? {
        do { _ = try await RemoteFailure.catching { try await call() } } catch { return error.problem?.code.text }
        return nil
    }

    @Test func aMachineIsBusyUntilItsJobEnds() async throws {
        let path = Operations.ShutDownMachine.Input.Path(machineId: "m1")
        let job = try await client.shutDownMachine(path: path, headers: .init(idempotencyKey: key())).accepted.body.json
        #expect(
            await code { try await client.shutDownMachine(path: path, headers: .init(idempotencyKey: key())).accepted }
                == "machineBusy")
        #expect(try await ended(job.id).state.known == .succeeded)
        #expect(try await state() == .off)
        let actions = try await client.getMachine(path: .init(machineId: "m1")).ok.body.json.summary.actions
        #expect(actions.first { $0.kind.known == .start }?.isAvailable == true)
        #expect(actions.first { $0.kind.known == .shutDown }?.problem?.code.known == .machineNotRunning)
    }

    @Test func aJobThatFailsLeavesTheMachineAsItWas() async throws {
        mac.api.failNext(.suspend, with: ProblemError(409, .cannotSuspend, "The disk is full."))
        let job = try await client.suspendMachine(
            path: .init(machineId: "m1"), headers: .init(idempotencyKey: key())
        ).accepted.body.json
        let ended = try await ended(job.id)
        #expect(ended.state.known == .failed && ended.problem?.title == "The disk is full.")
        #expect(try await state() == .running)
    }

    @Test func aMachineIsCreatedOnceTheDownloadIsThere() async throws {
        let creation = try await client.createMachine(
            headers: .init(idempotencyKey: key()),
            body: .json(.init(systemId: "debian", name: "build", password: "x"))
        ).accepted.body.json
        #expect(creation.state.known == .running)
        #expect(try await ended(#require(creation.jobId)).state.known == .succeeded)
        #expect(try await client.listMachines().ok.body.json.items.contains { $0.name == "build" })
        #expect(try await client.listCreations().ok.body.json.items.isEmpty)
        #expect(
            await code {
                try await client.createMachine(
                    headers: .init(idempotencyKey: key()),
                    body: .json(.init(systemId: "debian", name: "Build", password: "x"))
                ).accepted
            } == "machineExists")
    }

    @Test func aCreationThatStoppedGoesOnOrGoesAway() async throws {
        func create(_ name: String) async throws -> String {
            mac.api.failNext(.create, with: ProblemError(502, .imageUnavailable, "The download stopped."))
            let creation = try await client.createMachine(
                headers: .init(idempotencyKey: key()), body: .json(.init(systemId: "debian", name: name, password: "x"))
            ).accepted.body.json
            #expect(try await ended(#require(creation.jobId)).state.known == .failed)
            let stopped = try await client.getCreation(path: .init(creationId: creation.id)).ok.body.json
            #expect(stopped.state.known == .stopped && stopped.problem?.title == "The download stopped.")
            return creation.id
        }
        let again = try await client.resumeCreation(path: .init(creationId: create("one"))).accepted.body.json
        #expect(try await ended(#require(again.jobId)).state.known == .succeeded)
        _ = try await client.deleteCreation(
            path: .init(creationId: create("two")), headers: .init(idempotencyKey: key())
        ).noContent
        #expect(try await client.listCreations().ok.body.json.items.isEmpty)
    }

    @Test func aSettingThatNeedsTheMachineOff() async throws {
        let read = try await client.getSettings(path: .init(machineId: "m1")).ok
        #expect(try read.body.json.cpuCount?.editing.isEditable == false)
        #expect(
            await code {
                try await client.updateSettings(
                    path: .init(machineId: "m1"), headers: .init(ifMatch: read.headers.eTag),
                    body: .applicationMergePatchJson(.init(cpuCount: 8))
                ).ok
            } == "settingNeedsMachineOff")
        let job = try await client.shutDownMachine(
            path: .init(machineId: "m1"), headers: .init(idempotencyKey: key())
        ).accepted.body.json
        _ = try await ended(job.id)
        let changed = try await client.updateSettings(
            path: .init(machineId: "m1"), headers: .init(ifMatch: read.headers.eTag),
            body: .applicationMergePatchJson(.init(cpuCount: 8))
        ).ok
        #expect(try changed.body.json.cpuCount?.value == 8)
        #expect(try await client.listMachines().ok.body.json.items.first?.cpuCount == 8)
    }

    @Test func aRevertSavesFirstWhatItSaid() async throws {
        let page = try await client.listSnapshots(path: .init(machineId: "m1")).ok.body.json
        #expect(page.savesFirst.known == .diskAndMemory)
        func revert(_ saves: Components.Schemas.SavedFirst) async throws -> Components.Schemas.Job {
            try await client.revertSnapshot(
                path: .init(machineId: "m1", snapshotId: "s2"), headers: .init(idempotencyKey: key()),
                body: .json(.init(savesFirst: saves))
            ).accepted.body.json
        }
        #expect(await code { try await revert(.init(.nothing)) } == "changedSinceShown")
        let job = try await ended(revert(page.savesFirst).id)
        let snapshots = try await client.listSnapshots(path: .init(machineId: "m1")).ok.body.json.items
        #expect(snapshots.first?.id == job.result?.savedSnapshotId && snapshots.count == page.items.count + 1)
    }

    @Test func aRevertTurnsOffWhatRunsAndThenDoesWhatTheSnapshotHolds() async throws {
        func revert(to snapshot: String) async throws {
            let saves = try await client.listSnapshots(path: .init(machineId: "m1")).ok.body.json.savesFirst
            let job = try await client.revertSnapshot(
                path: .init(machineId: "m1", snapshotId: snapshot), headers: .init(idempotencyKey: key()),
                body: .json(.init(savesFirst: saves))
            ).accepted.body.json
            #expect(try await ended(job.id).state.known == .succeeded)
        }
        func turnsOff() async throws -> [Bool] {
            [
                try await client.listSnapshots(path: .init(machineId: "m1")).ok.body.json.turnsOff,
                try await client.getSessionUndo(path: .init(machineId: "m1")).ok.body.json.turnsOff,
            ]
        }
        #expect(try await turnsOff() == [true, true])
        try await revert(to: "s2")
        #expect(try await state() == .running)
        let withMemory = try #require(
            try await client.listSnapshots(path: .init(machineId: "m1")).ok.body.json.items.first)
        #expect(withMemory.contents.known == .diskAndMemory)

        let job = try await client.shutDownMachine(
            path: .init(machineId: "m1"), headers: .init(idempotencyKey: key())
        ).accepted.body.json
        _ = try await ended(job.id)
        #expect(try await turnsOff() == [false, false])
        try await revert(to: "s2")
        #expect(try await state() == .off)
        try await revert(to: withMemory.id)
        #expect(try await state() == .running)
    }
}
