import Foundation
import OSMatesApplication
import OSMatesDomain
import OSMatesExpectations
import OSMatesPresentation
import OSMatesTesting
import Testing

// Offline machines, Move to… and Show in Finder, and the creator's volume (ADR-0159).
@Suite struct MachineVolumeActionsTests {
    static let drive = MachineVolume(
        id: "7A1B2C3D-0000-4000-8000-0000000000E7", name: "Samsung T7", canLeaveTheMac: true)
    // No UUID, so its mount point is its ID.
    static let disc = MachineVolume(id: "/Volumes/Disc", name: "Disc", format: "udf", refusal: .notAPFS)

    @Test func anOfflineMachineDoesNothingButShowWhatAgentsDid() {
        let condition = MachineCondition(phase: .offline, origin: .library, volume: "Samsung T7")
        let actions = MachineActions(condition)

        for action in MachineAction.allCases where action != .showActivity && action != .showRecordings {
            #expect(actions.refusal(of: action) == .phase(.offline), "\(action)")
        }
        #expect(actions.allows(.showActivity) && actions.allows(.showRecordings))
        #expect(MachineStatus(condition).phase == .offline(volume: "Samsung T7"))
        #expect(actions.items(in: .libraryContextMenu).isEmpty)
    }

    @Test func aShutDownLibraryMachineMoves() {
        for phase in [MachineCondition.Phase.stopped, .failed] {
            #expect(MachineActions(MachineCondition(phase: phase, origin: .library)).allows(.moveToVolume))
        }
        for phase in [MachineCondition.Phase.running, .paused, .starting, .stopping, .suspended] {
            #expect(
                MachineActions(MachineCondition(phase: phase, origin: .library, hasWorker: true)).refusal(
                    of: .moveToVolume) == .phase(phase))
        }
        #expect(!MachineActions(MachineCondition(phase: .stopped, origin: .temporary)).allows(.moveToVolume))
        #expect(!MachineActions(MachineCondition(phase: .stopped, origin: .specFile)).allows(.moveToVolume))
        #expect(
            MachineActions(MachineCondition(phase: .stopped, origin: .library, isCompacting: true)).refusal(
                of: .moveToVolume) == .compacting)
    }

    @Test func aMoveHoldsTheMachine() {
        let actions = MachineActions(MachineCondition(phase: .stopped, origin: .library, isMoving: true))

        for action in [MachineAction.start, .delete, .moveToVolume, .compactDisk] {
            #expect(actions.refusal(of: action) == .moving, "\(action)")
        }
    }

    @Test func showInFinderIsForABundle() {
        #expect(
            MachineActions(MachineCondition(phase: .running, origin: .library, hasWorker: true)).allows(.showInFinder))
        #expect(MachineActions(MachineCondition(phase: .stopped, origin: .temporary)).allows(.showInFinder))
        #expect(!MachineActions(MachineCondition(phase: .running, origin: .specFile)).allows(.showInFinder))
        #expect(
            !MachineActions(MachineCondition(phase: .creating(.preparing), origin: .installation)).allows(.showInFinder)
        )
    }

    @Test func theMenusOfferBoth() {
        let actions = MachineActions(MachineCondition(phase: .stopped, origin: .library))

        for placement in [ActionPlacement.libraryContextMenu, .machineMenu] {
            let offered = actions.items(in: placement).joined().filter(\.isEnabled).map(\.action)
            #expect(offered.contains(.showInFinder) && offered.contains(.moveToVolume), "\(placement)")
        }
    }

    @Test func theListingsOfflineMachineIsAnOfflineEntry() throws {
        let configuration = MachineConfiguration(
            name: "dev", cpuCount: 2, memorySize: 2 << 30, diskSize: 8 << 30,
            network: .nat(macAddress: MACAddress("02:05:a7:de:00:01")!), account: GuestAccount(user: "me"))
        let listing = LibraryListing(machines: [
            ListedMachine(
                status: VirtualMachineStatus(id: configuration.id, name: "dev", state: .offline),
                configuration: configuration, volume: "Samsung T7", volumeID: Self.drive.id),
            ListedMachine(
                status: VirtualMachineStatus(id: VirtualMachineID(), name: "web", state: .stopped),
                configuration: MachineConfiguration(
                    name: "web", cpuCount: 2, memorySize: 2 << 30, diskSize: 8 << 30,
                    network: .nat(macAddress: MACAddress("02:05:a7:de:00:02")!), account: GuestAccount(user: "me")),
                bundle: "/Users/me/Library/Application Support/OSMates/Machines/web.osmate"),
        ])

        let entries = LibraryEntry.items(from: listing, templates: [])

        let offline = try #require(entries.first { $0.name == "dev" })
        #expect(offline.isOffline && offline.volume == "Samsung T7" && offline.isInLibrary && !offline.canStart)
        #expect(offline.volumeID == Self.drive.id)
        let web = try #require(entries.first { $0.name == "web" })
        #expect(web.bundle?.lastPathComponent == "web.osmate" && web.canMove && web.canShowInFinder)
    }

    // Two drives can share a name; only the UUID tells them apart.
    @Test func aNameTwoAttachedVolumesHaveIsRefused() throws {
        let twin = MachineVolume(id: "11111111-0000-4000-8000-000000000000", name: "Samsung T7")
        let away = MachineVolume(
            id: "22222222-0000-4000-8000-000000000000", name: "Backup", isAttached: false, refusal: .notAttached)
        let backup = MachineVolume(id: "33333333-0000-4000-8000-000000000000", name: "Backup")
        let volumes = [Self.drive, twin, away, backup]

        #expect(throws: VolumeProblem.sameName("Samsung T7")) { try MachineVolume.named("Samsung T7", in: volumes) }
        #expect(try MachineVolume.named(twin.id.lowercased(), in: volumes) == twin)
        #expect(try MachineVolume.named("Backup", in: volumes) == backup, "the attached one")
        #expect(throws: VolumeProblem.noSuchVolume("Data")) { try MachineVolume.named("Data", in: volumes) }
    }

    @Test(
        arguments: [
            (VolumeRefusal?.none, "apfs", "T7"), (.notAPFS, "exfat", "T7 (ExFAT, not APFS)"),
            (.notAPFS, "udf", "T7 (UDF, not APFS)"), (.notAPFS, nil, "T7 (not APFS)"),
            (.readOnly, "apfs", "T7 (read-only)"), (.notLocal, "smbfs", "T7 (network volume)"),
            (.notAttached, nil, "T7 (not attached)"), (.unreadable, "apfs", "T7 (can't be read)"),
        ] as [(VolumeRefusal?, String?, String)])
    func aRefusedVolumesNameSaysWhy(_ refusal: VolumeRefusal?, _ format: String?, _ name: String) {
        #expect(
            MachineVolume(id: "t7", name: "T7", format: format, refusal: refusal).nameWithRefusal(in: .english) == name)
    }
}

// The creator's Volume picker reaches the request and the estimate (ADR-0159).
extension MachineCreatorModelTests {
    @Test func takesTheVolumeChosenForTheMachine() async throws {
        await store.addVolume(MachineVolumeActionsTests.drive)
        let model = try await makeModel()
        await model.load()
        try choose("debian-13", in: model)
        model.name = "dev"

        #expect(model.volumes.map(\.name) == ["Macintosh HD", "Samsung T7"])
        #expect(model.chosenVolume?.isStartup == true && model.request?.volume == nil)

        model.volume = MachineVolumeActionsTests.drive.id

        #expect(model.request?.volume == MachineVolumeActionsTests.drive.id)
        try await observing { model.estimate?.volumeName == "Samsung T7" }
    }

    @Test func theVolumesFollowDrivesWhileTheFormIsOpen() async throws {
        let model = try await makeModel()
        await model.load()
        try choose("debian-13", in: model)
        model.name = "dev"
        #expect(model.volumes.map(\.name) == ["Macintosh HD"])

        await store.addVolume(MachineVolumeActionsTests.drive)
        await store.addVolume(MachineVolumeActionsTests.disc)
        await model.loadVolumes()
        #expect(model.volumes.map(\.name) == ["Macintosh HD", "Samsung T7", "Disc"])
        model.volume = MachineVolumeActionsTests.disc.id
        await model.loadVolumes()
        #expect(model.volume == nil, "no machine can go there")

        model.volume = MachineVolumeActionsTests.drive.id
        await store.detach(MachineVolumeActionsTests.drive.id)
        await model.loadVolumes()
        #expect(model.volumes.map(\.name) == ["Macintosh HD", "Disc"])
        #expect(model.chosenVolume?.isStartup == true && model.request?.volume == nil)
    }

    // An import goes to the chosen drive, measured by what its disks can take (#731).
    @Test func anImportTakesTheVolumeChosenForIt() async throws {
        await store.addVolume(
            MachineVolumeActionsTests.drive,
            space: LibraryVolume(name: "Samsung T7", available: 200 << 30, free: 200 << 30))
        let (model, _) = try await importModel(.linuxSample())
        await model.load()
        try choose(MachineTemplate.importID, in: model)
        await model.chooseImport(try source(), at: nil)
        #expect(model.request?.volume == nil)

        model.volume = MachineVolumeActionsTests.drive.id

        #expect(model.request?.volume == MachineVolumeActionsTests.drive.id)
        try await observing { model.isEstimateCurrent && model.estimate?.volumeName == "Samsung T7" }
        #expect(model.estimate?.needed == (6 << 30) + (64 << 20), "both disks")
        #expect(model.missingSpace == nil && !model.mayNotFit && model.canCreate)

        model.bringsOtherDisks = false
        try await observing { model.isEstimateCurrent }
        #expect(model.estimate?.needed == 6 << 30)
    }

    // Sparse disks take all they hold, as osmatesd refuses them; a RAW one's zeros take nothing.
    @Test func anImportThatCannotFitWaitsForRoomAndOneThatMightNotSaysSo() async throws {
        await store.addVolume(
            MachineVolumeActionsTests.drive, space: LibraryVolume(name: "Samsung T7", available: 5 << 30, free: 5 << 30)
        )
        let (sparse, _) = try await importModel(.linuxSample(otherDisks: 0))
        await sparse.load()
        try choose(MachineTemplate.importID, in: sparse)
        await sparse.chooseImport(try source(), at: nil)
        sparse.volume = MachineVolumeActionsTests.drive.id
        try await observing { sparse.isEstimateCurrent && sparse.estimate?.volumeName == "Samsung T7" }
        #expect(sparse.missingSpace == 1 << 30 && !sparse.mayNotFit && !sparse.canCreate)

        let (raw, _) = try await importModel(.macOSSample())
        await raw.load()
        try choose(MachineTemplate.importID, in: raw)
        await raw.chooseImport(try source(), at: nil)
        raw.volume = MachineVolumeActionsTests.drive.id
        try await observing { raw.isEstimateCurrent && raw.estimate?.volumeName == "Samsung T7" }
        #expect(raw.missingSpace == nil && raw.mayNotFit && raw.canCreate)
        #expect(!raw.problems.contains { $0.field == .diskSize }, "said once")
    }

    @Test func aMacOSImportOnADriveSaysWhatICloudDoes() async throws {
        await store.addVolume(MachineVolumeActionsTests.drive)
        for (survey, says) in [(ImportSurvey.macOSSample(), true), (.sample(), false)] {
            let (model, _) = try await importModel(survey)
            await model.load()
            try choose(MachineTemplate.importID, in: model)
            await model.chooseImport(try source(), at: nil)
            model.volume = MachineVolumeActionsTests.drive.id
            #expect((model.volumeNote(in: .english) != nil) == says)
        }
    }

    @Test func aMacOSMachineOnADriveSaysWhatICloudDoes() async throws {
        await store.addVolume(MachineVolumeActionsTests.drive)
        let model = try await makeModel()
        await model.load()
        try choose("macos", in: model)
        model.name = "mac"
        #expect(model.volumeNote(in: .english) == nil)

        model.volume = MachineVolumeActionsTests.drive.id

        #expect(
            model.volumeNote(in: .english)
                == "If mac starts on another Mac, it gets a new identity there, and iCloud in it asks you to sign in again."
        )
    }
}
