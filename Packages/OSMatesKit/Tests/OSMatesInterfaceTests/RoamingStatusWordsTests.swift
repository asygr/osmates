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
        let words = [
            Self.entry(.parked), Self.entry(.anotherMac), Self.entry(.fork), Self.entry(.thisMac),
            Self.entry(.enabling),
            Self.entry(.moving), Self.entry(.missing), Self.entry(.thisMac, state: .running),
        ].map(LibraryWords.status)
        #expect(Set(words).count == words.count)
        for place in [RoamingMachineStatus.Place.anotherMac, .fork] {
            #expect(LibraryWords.status(of: Self.entry(place, macName: "Studio")).contains("“Studio”"))
        }
    }

    // A copy whose store holds no pointer for it doesn't start, and says why, as `roam status` does.
    @Test func aCopyWithNoPointerSaysWhyItDoesntStart() throws {
        let entry = Self.entry(.missing)
        let refusal = try #require(entry.actions.refusal(of: .start))
        #expect(OverviewWords.reason(refusal, of: entry) != nil)
        let status = try #require(entry.configuration?.roamingStatus)
        #expect(OverviewWords.roaming(status, isRunning: false)?.title.contains("“home”") == true)
    }

    @Test func aJobSaysWhatItDoes() {
        var entry = Self.entry(.thisMac)
        let idle = LibraryWords.status(of: entry)
        entry.roam = LibraryEntry.RoamJob(job: JobID(), kind: .checkpoint)
        let checkpoint = LibraryWords.status(of: entry)
        #expect(checkpoint != idle)
        #expect(entry.actions.refusal(of: .start) == .roamJob)
        entry.roam?.kind = nil
        #expect(![idle, checkpoint].contains(LibraryWords.status(of: entry)))
    }

    // Cancel stops a first checkpoint, after which the machine doesn't start until it roams again or stops roaming.
    @Test func aCancelSaysWhatItLeaves() {
        let enable = OverviewWords.cancelHelp(LibraryEntry.RoamJob(job: JobID(), kind: .enable))
        #expect(enable != OverviewWords.cancelHelp(LibraryEntry.RoamJob(job: JobID(), kind: .moveHere)))
    }

    @Test func aSearchFindsParkedMachines() {
        let words = LibraryWords.rowWords
        #expect(Self.entry(.parked).matches("parked", statusText: words.status, systemText: words.system))
    }

    @Test func aRefusedActionNamesTheMacThatHasIt() throws {
        let entry = Self.entry(.anotherMac, macName: "Studio")
        let refusal = try #require(entry.actions.refusal(of: .start))
        #expect(OverviewWords.reason(refusal, of: entry)?.contains("“Studio”") == true)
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
        #expect(entry.actions.allows(.start))
        #expect(LibraryWords.status(of: entry) == MachineStatus.Phase.stopped.title())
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
        #expect(anotherMac.title.contains("“Studio”") && anotherMac.text.contains("4"))
        away.place = .fork
        let running = try #require(OverviewWords.roaming(away, isRunning: true))
        #expect(
            running.text.contains("“Studio”") && running.text != OverviewWords.roaming(away, isRunning: false)?.text)
        away.place = .parked
        #expect(OverviewWords.roaming(away, isRunning: false)?.title.contains("“home”") == true)
    }

    // The forced move asks as `osmates roam move-here --force` does: the Mac and the checkpoint it takes, or for a pointer
    // that doesn't verify the newest checkpoint that does, and what the copy here loses.
    @Test func theAlertsSayWhatAParkAndAForcedMoveCost() throws {
        let park = ConfirmationWords.park(machine: "win", store: "home")
        #expect(park.title.contains("“win”") && park.message.contains("“home”"))
        var status = RoamingMachineStatus(
            store: "home", roamingID: "r", machine: "win", place: .anotherMac, macName: "Studio", sequence: 7,
            checkpointAt: .now)
        let move = ConfirmationWords.forcedMove(status)
        #expect(move.title.contains("“win”") && move.title.contains("“Studio”") && move.message.contains("7"))
        status.macName = nil
        status.mac = "ab12"
        #expect(ConfirmationWords.forcedMove(status).title.contains("“ab12”"), "the CLI's device ID")
        status.unverified = .init(sequence: 6, madeAt: .now)
        let unverified = ConfirmationWords.forcedMove(status).message
        // The bare digit may stand in the checkpoint's time.
        #expect(unverified.contains("“home”") && unverified.contains("6, from"))
        #expect(!unverified.contains("7, from"))
    }

    @Test func aStoreSaysWhatItsProviderPromises() throws {
        let r2 = try #require(URL(string: "https://acct.r2.cloudflarestorage.com"))
        let minio = try #require(URL(string: "https://minio.example.net"))
        #expect(RoamingWords.tier(RoamingTier(endpoint: r2), tested: true).contains("Cloudflare R2"))
        #expect(
            RoamingWords.tier(RoamingTier(endpoint: minio), tested: false)
                != RoamingWords.tier(RoamingTier(endpoint: minio), tested: true))
        let location = try RoamingStoreLocation(endpoint: minio, region: "r", bucket: "vms", prefix: "team")
        #expect(RoamingWords.location(location) == "vms/team")
        let fingerprint = try #require(DeviceFingerprint(hex: String(repeating: "ab", count: 32)))
        let unnamed = RoamingDevice(device: "d", name: nil, fingerprint: fingerprint, keyKind: .software)
        #expect(!RoamingSettingsView.name(unnamed).isEmpty)
    }

    // Ask to Join and Check Again send one request, and each failure says which failed.
    @Test func aFailedJoinSaysWhatThePersonAsked() async throws {
        let service = ScriptedRoamingService()
        service.fail(.join(store: "lab", recoveryKey: nil), with: ServiceError.invalidInput("no"))
        let model = RoamingSettingsModel(service: service) { nil }

        await model.askToJoin("lab")
        let ask = RoamingWords.failure(try #require(model.failure))
        #expect(ask.contains("“lab”"))
        await model.checkJoin("lab")
        #expect(RoamingWords.failure(try #require(model.failure)) != ask)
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
        let line = MachineStatus.Phase.away(.elsewhere(mac: "Studio", since: .now)).title()
        #expect(line.contains("“Studio”") && line.contains(" today"), "\(line)")
    }
}
