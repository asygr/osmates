import Foundation
import OSMatesDomain
import OSMatesPresentation
import Testing

@testable import OSMatesInterface

struct OverviewWordsTests {
    // An attached drive macOS keeps OSMates from is not one to attach (ADR-0159).
    @MainActor @Test func anOfflineMachineSaysWhetherItsVolumeIsAwayOrUnreadable() {
        func words(_ end: MachineEnd) -> String {
            var machine = LibraryFixtures.machine("dev", .linux, .offline)
            machine.status.detail = .ended(end)
            machine.volume = "Samsung T7"
            let listing = LibraryListing(machines: [machine], creations: [])
            return LibraryEntry.items(from: listing, templates: []).map(OverviewWords.offline).joined()
        }
        #expect(words(.volumeDetached("Samsung T7")).contains("isn’t attached"))
        #expect(words(.volumeUnreadable("Samsung T7")).contains("Files & Folders"))
    }

    static func creation(_ step: CreationStep, image: String) -> LibraryEntry {
        let request = MachineRequest(name: "dev", image: image, cpuCount: 2, memorySize: 2 << 30, diskSize: 8 << 30)
        let listing = LibraryListing(
            machines: [],
            creations: [
                CreationStatus(creation: MachineCreation(request: request), state: .inProgress(step: step, job: nil))
            ])
        return LibraryEntry.items(from: listing, templates: MachineTemplate.catalog())[0]
    }

    // A Linux desktop's set-up is not macOS'; a download loses nothing kept, so nothing asks.
    @Test func stoppingACreationNamesWhatInstalls() throws {
        let desktop = try #require(
            ConfirmationWords.stopCreating(Self.creation(.installingDesktop(fraction: 0.3), image: "debian-13-desktop"))
        )
        #expect(desktop.title.contains("“dev”") && !desktop.title.contains("macOS"))
        let windows = try #require(ConfirmationWords.stopCreating(Self.creation(.installingWindows, image: "windows")))
        #expect(windows.title.contains("Windows"))
        let macOS = try #require(
            ConfirmationWords.stopCreating(Self.creation(.installingMacOS(fraction: 0.5), image: "macos")))
        #expect(macOS.title.contains("macOS"))
        #expect(
            ConfirmationWords.stopCreating(Self.creation(.downloading(received: 1, total: 2), image: "debian-13"))
                == nil)
    }

    // Without osmatesd's count, the alert names the snapshots without one.
    @Test func deletingSaysWhatGoes() {
        func message(_ snapshots: Int?, savesPassword: Bool = false, isCreation: Bool = false) -> String {
            ConfirmationWords.delete(
                machine: "dev", isCreation: isCreation, snapshots: snapshots, savesPassword: savesPassword
            ).message
        }
        #expect(message(nil).contains("snapshots") && !message(0).contains("snapshot"))
        #expect(message(3, savesPassword: true).contains("3 snapshots"))
        #expect(message(0, savesPassword: true).contains("password") && !message(0).contains("password"))
        #expect(message(0, isCreation: true) != message(0))
    }

    // A roaming machine here says what its store keeps, and offers what takes it out first (ADR-0260 point 23).
    @Test func deletingARoamingMachineHereOffersItsStepsFirst() {
        let words = ConfirmationWords.delete(machine: "dev", isCreation: false, snapshots: 0, savesPassword: false)
        let here = ConfirmationWords.delete(words, roamingThrough: "home", isEnabling: false)
        #expect(here.steps.count == 2 && here.words.action == words.action)
        #expect(here.words.message.contains("“home”") && here.words.message.hasSuffix(words.message))
        let enabling = ConfirmationWords.delete(words, roamingThrough: "home", isEnabling: true)
        #expect(enabling.steps == [here.steps[1]] && enabling.words.message != here.words.message)
    }

    // Each ask reads the machine osmatesd last gave: stopped, nothing is turned off; started since, it is; unknown, the
    // words say both (ADR-0077 point 10).
    @MainActor
    @Test func undoingASessionReadsTheMachineAsItIsNow() {
        let configuration = MachineConfiguration(
            name: "dev", cpuCount: 2, memorySize: 2 << 30, diskSize: 8 << 30, network: nil,
            account: GuestAccount(user: "alex"))
        var snapshot = SnapshotRecord(
            name: "Before Codex", createdAt: .now, includesMemory: false,
            hardware: MachineHardware(cpuCount: 2, memorySize: 2 << 30, diskSize: 8 << 30, display: nil))
        snapshot.session = AgentSessionMark(
            clientKey: "codex", clientName: "Codex",
            session: .process(MachineOwner(processIdentifier: 500, startedAt: .now)),
            startedAt: .now)
        func info(_ state: VirtualMachineState) -> MachineInfo {
            MachineInfo(
                status: VirtualMachineStatus(id: configuration.id, name: "dev", state: state),
                configuration: configuration)
        }

        let words = [info(.stopped), info(.running), nil].map {
            ConfirmationWords.undoAgentSession(of: "dev", to: snapshot, info: $0)
        }
        #expect(Set(words.map(\.message)).count == 3)
        #expect(words.allSatisfy { $0.title.contains("Codex") && $0.title.contains("“dev”") })
    }

    @Test func compactingSaysWhatItNeeds() {
        let plan = LibraryModel.CompactionPlan(neededSpace: 53 << 30, keptByCopies: 50 << 30, littleRoomLeft: 12 << 30)
        let words = ConfirmationWords.compact(machine: "dev", plan: plan)
        #expect(
            words.message.contains(Formats.fileSize(53 << 30)) && words.message.contains(Formats.fileSize(12 << 30)))
        #expect(words.message.contains(Formats.fileSize(50 << 30)))
    }

    // A disc's words for each reason the engine gives (ADR-0152).
    @Test func eachDiscReasonHasWords() {
        #expect(Set(DiscNotNow.allCases.map(OverviewWords.disc)).count == DiscNotNow.allCases.count)
        #expect(OverviewWords.disc(LibraryEntry.DiscBlock.paused) == OverviewWords.disc(DiscNotNow.paused))
    }

    @Test func aMachineFromASpecFileOrATemporaryOneSaysHowLongItStays() throws {
        var temporary = MachineOverviewFactsWords.entry(ephemeral: true)
        let deleted = try #require(OverviewWords.origin(temporary))
        temporary.configuration = nil
        temporary.isInLibrary = false
        #expect(OverviewWords.origin(temporary) != nil && OverviewWords.origin(temporary) != deleted)
        #expect(OverviewWords.origin(MachineOverviewFactsWords.entry(ephemeral: false)) == nil)
    }

    @Test func anAgentSandboxSaysWhatItShares() throws {
        var sandbox = MachineOverviewFactsWords.entry(ephemeral: true)
        let temporary = OverviewWords.lifetime(sandbox)
        let deleted = try #require(OverviewWords.origin(sandbox))
        sandbox.configuration?.preset = .agentSandbox
        let preset = OverviewWords.lifetime(sandbox)
        #expect(preset != temporary)
        #expect(OverviewWords.origin(sandbox)?.hasPrefix(deleted) == true && OverviewWords.origin(sandbox) != deleted)
        sandbox.isInLibrary = false
        #expect(![temporary, preset].contains(OverviewWords.lifetime(sandbox)))
    }
}

enum MachineOverviewFactsWords {
    static func entry(ephemeral: Bool) -> LibraryEntry {
        let configuration = MachineConfiguration(
            name: "dev", cpuCount: 2, memorySize: 2 << 30, diskSize: 8 << 30, network: nil,
            account: GuestAccount(user: "alex"), isEphemeral: ephemeral)
        let status = VirtualMachineStatus(id: configuration.id, name: "dev", state: .stopped)
        return LibraryEntry.items(
            from: LibraryListing(
                machines: [ListedMachine(status: status, configuration: configuration)], creations: []),
            templates: [])[0]
    }
}
