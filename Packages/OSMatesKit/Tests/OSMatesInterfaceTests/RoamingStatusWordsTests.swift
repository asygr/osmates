import Foundation
import OSMatesDomain
import OSMatesPresentation
import Testing

@testable import OSMatesInterface

// Where a roaming machine is, as its row, its status and its refused actions say it (ADR-0260 point 23).
@MainActor
@Suite struct RoamingStatusWordsTests {
    static func entry(_ place: RoamingMachineStatus.Place, state: VirtualMachineState = .stopped, macName: String? = nil)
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
    }

    @Test func aJobSaysWhatItDoes() {
        var entry = Self.entry(.thisMac)
        entry.roam = LibraryEntry.RoamJob(job: JobID(), kind: .checkpoint)
        #expect(LibraryWords.status(of: entry) == "Taking a Checkpoint")
        #expect(entry.actions.refusal(of: .start) == .roamJob)
        entry.roam?.kind = nil
        #expect(LibraryWords.status(of: entry) == "Working with Its Store")
    }

    @Test func aSearchFindsParkedMachines() {
        let words = LibraryWords.rowWords
        #expect(Self.entry(.parked).matches("parked", statusText: words.status, systemText: words.system))
    }

    @Test func aRefusedActionNamesTheMacThatHasIt() {
        let entry = Self.entry(.anotherMac, macName: "Studio")
        let refusal = entry.actions.refusal(of: .start)
        #expect(refusal.flatMap { OverviewWords.reason($0, of: entry) } == "It’s on “Studio”. Move it here first.")
        #expect(OverviewWords.away(.fork(mac: nil)) == "A forced move took it to another Mac. This copy no longer starts.")
        #expect(OverviewWords.reason(.roams, of: entry) == "A machine that roams can’t be a template.")
    }

    @Test func theTimeReadsInTheSentence() {
        let since = Date.now
        let line = MachineStatus.Phase.away(.elsewhere(mac: "Studio", since: since)).title()
        #expect(line.hasPrefix("On “Studio” since today"))
        #expect(!line.contains("—"))
    }
}
