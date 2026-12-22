import Foundation
import OSMatesApplication
import OSMatesDomain
import OSMatesPresentation
import OSMatesTesting
import Testing

@testable import OSMatesInterface

// Where a roaming machine is, as its row, its status and its refused actions say it (ADR-0260 point 23).
@MainActor
@Suite struct RoamingStatusWordsTests {
    static func entry(
        _ place: RoamingMachineStatus.Place, state: VirtualMachineState = .stopped, macName: String? = nil
    )
        -> LibraryEntry
    {
        var machine = LibraryFixtures.machine("win", .windows, state)
        let status = RoamingMachineStatus(
            store: "home", roamingID: "r", machine: "win", place: place, mac: "ab12", macName: macName)
        machine.configuration?.roaming = MachineRoaming(store: "home", roamingID: "r", mac: nil)
        machine.configuration?.roamingStatus = status
        return LibraryEntry.items(from: LibraryListing(machines: [machine], creations: []), templates: [])[0]
    }

    @Test func aRowSaysWhereTheMachineIs() {
        #expect(LibraryWords.status(of: Self.entry(.parked)) == "Parked")
        #expect(LibraryWords.status(of: Self.entry(.anotherMac, macName: "Studio")) == "On “Studio”")
        #expect(LibraryWords.status(of: Self.entry(.anotherMac)) == "On Another Mac")
        #expect(LibraryWords.status(of: Self.entry(.fork, macName: "Studio")) == "Moved to “Studio”")
        #expect(LibraryWords.status(of: Self.entry(.thisMac)) == "Off on this Mac")
        #expect(LibraryWords.status(of: Self.entry(.thisMac, state: .running)) == "Running on this Mac")
        #expect(LibraryWords.accessibilityStatus(of: Self.entry(.thisMac)) == "Off, On this Mac")
        #expect(LibraryWords.status(of: Self.entry(.enabling)) == "First Checkpoint Not Done")
        #expect(LibraryWords.status(of: Self.entry(.moving)) == "Moving Here")
        #expect(LibraryWords.status(of: Self.entry(.missing)) == "No Pointer in Its Store")
    }

    // A copy whose store holds no pointer for it doesn't start, and says why, as `roam status` does.
    @Test func aCopyWithNoPointerSaysWhyItDoesntStart() throws {
        let entry = Self.entry(.missing)
        let refusal = try #require(entry.actions.refusal(of: .start))
        #expect(OverviewWords.reason(refusal, of: entry) == "Its store holds no pointer for it.")
        let status = try #require(entry.configuration?.roamingStatus)
        #expect(OverviewWords.roaming(status, isRunning: false)?.title == "No pointer in “home”")
    }

    @Test func aJobSaysWhatItDoes() {
        var entry = Self.entry(.thisMac)
        entry.roam = LibraryEntry.RoamJob(job: JobID(), kind: .checkpoint)
        #expect(LibraryWords.status(of: entry) == "Taking a Checkpoint")
        #expect(entry.actions.refusal(of: .start) == .roamJob)
        entry.roam?.kind = nil
        #expect(LibraryWords.status(of: entry) == "Working with Its Store")
    }

    // Cancel stops a first checkpoint, after which the machine doesn't start until it roams again or stops roaming.
    @Test func aCancelSaysWhatItLeaves() {
        let help = OverviewWords.cancelHelp(LibraryEntry.RoamJob(job: JobID(), kind: .enable))
        #expect(help == "Stop sending; the machine doesn’t start until you roam it again or stop roaming")
        #expect(OverviewWords.cancelHelp(LibraryEntry.RoamJob(job: JobID(), kind: .moveHere)).contains("stays"))
    }

    @Test func aSearchFindsParkedMachines() {
        let words = LibraryWords.rowWords
        #expect(Self.entry(.parked).matches("parked", statusText: words.status, systemText: words.system))
    }

    @Test func aRefusedActionNamesTheMacThatHasIt() {
        let entry = Self.entry(.anotherMac, macName: "Studio")
        let refusal = entry.actions.refusal(of: .start)
        #expect(refusal.flatMap { OverviewWords.reason($0, of: entry) } == "It’s on “Studio”. Move it here first.")
        #expect(
            OverviewWords.away(.fork(mac: nil)) == "A forced move took it to another Mac. This copy no longer starts.")
        #expect(OverviewWords.reason(.roams, of: entry) == "A machine that roams can’t be a template.")
    }

    // One that roams with no status from osmatesd stays a machine that roams: no template, and what moves it waits.
    @Test func oneWhoseStatusDidntReadIsSomewhereUnknown() {
        var machine = LibraryFixtures.machine("win", .windows, .stopped)
        machine.configuration?.roaming = MachineRoaming(store: "home", roamingID: "r", mac: nil)
        let entry = LibraryEntry.items(from: LibraryListing(machines: [machine], creations: []), templates: [])[0]

        #expect(entry.actions.refusal(of: .makeTemplate) == .roams)
        for action in [MachineAction.checkpoint, .park, .moveHere] {
            #expect(entry.actions.refusal(of: action) == .roaming(.unknown), "\(action)")
        }
        #expect(entry.actions.allows(.start) && LibraryWords.status(of: entry) == "Off")
        #expect(OverviewWords.reason(.roaming(.unknown), of: entry) == "This Mac can’t read where it is.")
    }

    // The Overview's notice: none for a machine here, the forced move's cost for a fork.
    @Test func theOverviewSaysWhatTheCopyIs() throws {
        let here = RoamingMachineStatus(store: "home", roamingID: "r", machine: "win", place: .thisMac)
        #expect(OverviewWords.roaming(here, isRunning: false) == nil)
        var away = here
        away.place = .anotherMac
        away.macName = "Studio"
        away.sequence = 4
        away.checkpointAt = .now
        let anotherMac = try #require(OverviewWords.roaming(away, isRunning: false))
        #expect(anotherMac.title == "On “Studio”" && anotherMac.text.hasPrefix("Its last checkpoint is 4, from today"))
        away.place = .fork
        let running = try #require(OverviewWords.roaming(away, isRunning: true))
        #expect(running.text.hasPrefix("“Studio” runs it now. This copy stops sending checkpoints."))
        away.place = .parked
        #expect(OverviewWords.roaming(away, isRunning: false)?.title == "Parked in “home”")
    }

    // The forced move asks as `osmates roam move-here --force` does: the Mac and the checkpoint it takes, or for a pointer
    // that doesn't verify the newest checkpoint that does, and what the copy here loses.
    @Test func theAlertsSayWhatAParkAndAForcedMoveCost() throws {
        let park = ConfirmationWords.park(machine: "win", store: "home")
        #expect(park.title == "Park “win”?" && park.message.contains("“home”") && park.action == "Park")
        var status = RoamingMachineStatus(
            store: "home", roamingID: "r", machine: "win", place: .anotherMac, macName: "Studio", sequence: 7,
            checkpointAt: .now)
        let move = ConfirmationWords.forcedMove(status)
        #expect(move.title == "Take “win” from “Studio”?" && move.action == "Take Machine")
        #expect(move.message.hasPrefix("This Mac takes it as of checkpoint 7, from today"))
        #expect(move.message.hasSuffix("a copy running there goes on until that Mac reads the pointer."))
        #expect(!move.message.contains("doesn’t verify"))
        status.macName = nil
        status.mac = "ab12"
        #expect(ConfirmationWords.forcedMove(status).title == "Take “win” from “ab12”?", "the CLI's device ID")
        status.unverified = .init(sequence: 6, madeAt: .now)
        let unverified = ConfirmationWords.forcedMove(status)
        #expect(unverified.title == "Take “win” Here?" && unverified.action == "Take Machine")
        #expect(
            unverified.message.hasPrefix(
                "Someone may have changed which Mac has it: its pointer in “home” doesn’t verify. This Mac takes its "
                    + "newest checkpoint that does, 6, from today"))
        #expect(unverified.message.hasSuffix("goes on until that Mac reads the pointer."))
        for words in [park, move, unverified] {
            #expect(!(words.title + words.message).contains("—"))
        }
    }

    @Test func aStoreSaysWhatItsProviderPromises() throws {
        let r2 = try #require(URL(string: "https://acct.r2.cloudflarestorage.com"))
        let minio = try #require(URL(string: "https://minio.example.net"))
        #expect(
            RoamingWords.tier(RoamingTier(endpoint: r2), tested: true)
                == "Cloudflare R2, which documents conditional writes")
        #expect(
            RoamingWords.tier(RoamingTier(endpoint: minio), tested: false)
                == "Its provider doesn’t document conditional writes, so OSMates tests them before it keeps the store.")
        #expect(
            RoamingWords.tier(RoamingTier(endpoint: minio), tested: true)
                == "A provider that doesn’t document conditional writes. The store passed the test.")
        let location = try RoamingStoreLocation(endpoint: minio, region: "r", bucket: "vms", prefix: "team")
        #expect(RoamingWords.location(location) == "vms/team")
        let fingerprint = try #require(DeviceFingerprint(hex: String(repeating: "ab", count: 32)))
        let unnamed = RoamingDevice(device: "d", name: nil, fingerprint: fingerprint, keyKind: .software)
        #expect(RoamingSettingsView.name(unnamed) == "Unknown Mac")
    }

    // Ask to Join and Check Again send one request, and each failure says which failed.
    @Test func aFailedJoinSaysWhatThePersonAsked() async throws {
        let service = ScriptedRoamingService()
        service.fail(.join(store: "lab", recoveryKey: nil), with: ServiceError.invalidInput("no"))
        let model = RoamingSettingsModel(service: service) { nil }

        await model.askToJoin("lab")
        #expect(RoamingWords.failure(try #require(model.failure)) == "This Mac could not ask to join “lab”")
        await model.checkJoin("lab")
        #expect(RoamingWords.failure(try #require(model.failure)) == "This Mac’s request could not be read")
    }

    // Settings offers what it can take itself, and Roaming Settings… only from Machine Settings.
    @Test func settingsOffersTheNextStepsItTakes() {
        let skewed = ServiceError.roaming(
            .storeRefused(store: "home", status: 403, code: "RequestTimeTooSkewed", reason: ""))
        #expect(RoamingRecovery.explanation(skewed).actions == [.openDateAndTime])
        let unknown = ServiceError.roaming(.unknownStore("home"))
        #expect(RoamingRecovery.explanation(unknown).actions.isEmpty)
        #expect(
            RoamingRecovery.explanation(unknown, performing: RoamingRecovery.performed.union([.roamingSettings]))
                .actions == [.roamingSettings(store: nil)])
    }

    @Test func theTimeReadsInTheSentence() {
        let since = Date.now
        let line = MachineStatus.Phase.away(.elsewhere(mac: "Studio", since: since)).title()
        #expect(line.hasPrefix("On “Studio” since today"))
        #expect(!line.contains("—"))
    }
}
