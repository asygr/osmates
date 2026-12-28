import Foundation
import OSMatesApplication
import OSMatesDomain
import OSMatesExpectations
import OSMatesTesting
import Testing

// Android from the zip the person chose, its updates and its copies (ADR-0299).
@Suite(.timeLimit(.minutes(1))) struct MachineLibraryAndroidTests {
    let world = UpdateWorld(offersAndroid: true)

    private func zip() throws -> HandedFile { try FakeHandedFiles.make(Data("zip".utf8), named: "phone.zip") }

    private func request(_ change: (inout MachineRequest) -> Void = { _ in }) throws -> MachineRequest {
        var request = MachineRequest(
            template: .android, name: "phone")
        request.installationFileName = "phone.zip"
        change(&request)
        return request
    }

    @discardableResult private func create() async throws -> MachineConfiguration {
        let creation = try await world.library.beginCreation(try request(), file: try zip())
        return try await world.library.finishAndroidCreation(creation, media: try zip()) { _ in }
    }

    private func update() async throws -> MachineConfiguration {
        try await world.supervisor.updateAndroid(named: "phone", from: try zip(), job: JobID())
    }

    private func image(version: String = "17", build: String, patch: String = "2026-12-05") -> AndroidImage {
        AndroidImage(version: version, build: build, buildID: "CP1A", securityPatch: patch, pageSize: 4096)
    }

    @Test func isAnUnknownImageAndNoJobWhileItIsNotOffered() async throws {
        let world = UpdateWorld(offersAndroid: false)
        await #expect(throws: ServiceError.unknownImage("android")) {
            _ = try await world.library.beginCreation(try request(), file: try zip())
        }
        let jobs: [JobRequest] = [
            .installApp(machine: "phone", files: ["/Users/me/base.apk"]),
            .updateAndroid(machine: "phone", file: "phone.zip"),
        ]
        for job in jobs {
            await #expect(throws: ServiceError.invalidInput("\(job.kind.rawValue) is not a job.")) {
                try await world.jobs.startJob(job, media: nil)
            }
        }
    }

    @Test func recordsWhatTheZipHolds() async throws {
        let machine = try await create()
        #expect(machine.operatingSystem == .android && machine.engine == .hypervisor)
        #expect(machine.cpuCount == 4 && machine.memorySize == 4 << 30 && machine.diskSize == 32 << 30)
        #expect(machine.source?.android == FakeImageProvider.androidImage && machine.source?.location == "phone.zip")
        #expect(machine.dataDisks?.map(\.file) == [MachineBundle.androidSystemDisk, MachineBundle.androidInstanceDisk])
        #expect(await world.store.androidSystems[machine.id] != nil)
        try machine.spec(in: world.store.bundle(for: machine.id)).validate()
    }

    @Test func refusesAnAccountSharesAndALocale() async throws {
        let changes: [(MachineRequestProblem, (inout MachineRequest) -> Void)] = [
            (MachineRequestProblem(.user, .accountNotForSystem), { $0.user = "me" }),
            (MachineRequestProblem(.user, .accountNotForSystem), { $0.password = "secret" }),
            (MachineRequestProblem(.language, .localeNotForSystem), { $0.locale = LocaleChoices(languages: ["de"]) }),
        ]
        for (problem, change) in changes {
            await #expect(throws: ServiceError.machineRequestRefused(problem)) {
                _ = try await world.library.beginCreation(try request(change), file: try zip())
            }
        }
    }

    @Test func aRefusedZipLeavesTheCreationWaitingForAnother() async throws {
        await world.images.setAndroid(failure: .changed(.super))
        await #expect(
            throws: ServiceError.androidImageRefused(creation: "phone", .changed(.super))
        ) { try await create() }
        #expect(try await world.library.creations().map(\.name) == ["phone"])
    }

    @Test func updatesAfterASnapshotAndGoesBackWithIt() async throws {
        let machine = try await create()
        let newer = image(build: "17999999", patch: "2027-01-05")
        await world.images.setAndroid(newer)

        let updated = try await update()

        #expect(updated.source?.android == newer && updated.source?.build == "17999999")
        #expect(updated.dataDisks?.first?.from.contains("17999999") == true)
        let snapshot = try #require(try await world.library.snapshots(of: updated).first)
        #expect(snapshot.name == "Before Android 17, build 17999999")
        #expect(snapshot.android == machine.source)

        let reverted = try await world.library.revert(updated, to: snapshot)
        #expect(reverted.source == machine.source && reverted.dataDisks == machine.dataDisks)
        let clone = try await world.library.clone(
            updated, files: nil, snapshot: snapshot, as: "copy", isEphemeral: false, owner: nil)
        #expect(clone.source == machine.source)
    }

    @Test func namesTheSnapshotBeforeAnUpdateUntilAndroidStarts() async throws {
        _ = try await create()
        await world.images.setAndroid(image(build: "17999998"))
        _ = try await update()
        await world.images.setAndroid(image(build: "17999999"))
        // The first update never started, so the way back is still the snapshot before it.
        let updated = try await update()
        let spec = try await world.library.startSpec(for: updated)
        #expect(spec.snapshotBeforeUpdate == "Before Android 17, build 17999998")

        _ = try await world.run(updated)
        try await world.supervisor.record(.signedIn(user: "Owner"), for: updated.id)
        let started = try await world.library.machine(named: "phone")
        #expect(started.source?.androidSavedAs == nil)
        #expect(try await world.library.startSpec(for: started).snapshotBeforeUpdate == nil)
    }

    @Test func refusesAnOlderAndroidAndTheSameOne() async throws {
        let machine = try await create()
        let refusals: [(AndroidImage, AndroidUpdateProblem)] = [
            (FakeImageProvider.androidImage, .sameBuild("17174557")),
            (image(version: "16", build: "2"), .olderVersion("16", than: "17")),
            (image(build: "3", patch: "2026-11-05"), .olderSecurityPatch("2026-11-05", than: "2026-12-05")),
            (image(build: "17087704"), .olderBuild("17087704", than: "17174557")),
        ]
        for (image, problem) in refusals {
            await world.images.setAndroid(image)
            await #expect(throws: ServiceError.androidUpdateRefused(machine: "phone", problem)) {
                try await update()
            }
        }
        #expect(try await world.library.snapshots(of: machine).isEmpty)
    }

    // Both as the boot data signs them, with one version and patch.
    @Test(arguments: [
        ("17174557", "17087704", AndroidUpdateProblem.olderBuild("17087704", than: "17174557")),
        ("17174557", "9999999", .olderBuild("9999999", than: "17174557")),
        ("17174557", "17174557", .sameBuild("17174557")), ("17087704", "17174557", nil),
        ("17174557", "eng.me.20261201", nil), ("eng.me.20261201", "17087704", nil),
    ]) func ordersBuildsOfOnePatchByTheirNumbers(_ own: String, _ new: String, _ problem: AndroidUpdateProblem?) {
        #expect(AndroidUpdateProblem(from: image(build: own), to: image(build: new)) == problem)
    }

    @Test func aRefusedOlderBuildNamesBothAndTheWayBack() {
        let explanation = AndroidUpdateProblem.olderBuild("17087704", than: "17174557").explanation(machine: "phone")
        let words = explanation.problem.description
        #expect(words.contains("17087704") && words.contains("17174557"))
        #expect(explanation.suggestion?.contains("snapshot from before") == true)
    }

    @Test func updatesNoRunningMachineAndNoOther() async throws {
        let machine = try await create()
        _ = try await world.run(machine)
        await #expect(throws: ServiceError.androidUpdateRefused(machine: "phone", .running)) { try await update() }
        let linux = try await world.createMachine()
        await #expect(throws: ServiceError.androidUpdateRefused(machine: linux.name, .notAndroid)) {
            try await world.supervisor.updateAndroid(named: linux.name, from: try zip(), job: JobID())
        }
    }

    @Test func keepsItsDataDisksSize() async throws {
        let machine = try await create()
        await #expect(throws: ServiceError.diskNotGrowable("phone", .notOnAndroid)) {
            _ = try await world.library.growDisk(of: machine, to: 64 << 30) { _ in }
        }
    }
}
