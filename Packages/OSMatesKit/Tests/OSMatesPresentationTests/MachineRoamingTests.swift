import Foundation
import OSMatesDomain
import Testing

@testable import OSMatesPresentation

// A roaming machine as the app gates and words it, mirroring osmatesd's refusals (ADR-0260 points 10, 12, 17 and 23).
@Suite struct MachineRoamingTests {
    static let away: [RoamingPlace] = [
        .parked, .elsewhere(mac: "Studio", since: .now), .fork(mac: "Studio"), .arriving,
    ]

    static func machine(_ place: RoamingPlace?, phase: MachineCondition.Phase = .stopped, job: Bool = false)
        -> MachineActions
    {
        MachineActions(MachineCondition(phase: phase, origin: .library, roaming: place, isRoamJobRunning: job))
    }

    @Test(arguments: away) func anAwayMachineNeitherRunsNorChangesHere(_ place: RoamingPlace) {
        let actions = Self.machine(place)
        for action in [MachineAction.start, .takeSnapshot, .openSettings, .rename, .compactDisk, .exportDisk, .isolate]
        {
            #expect(actions.refusal(of: action) == .roaming(place), "\(action)")
        }
        #expect(actions.refusal(of: .makeTemplate) == .roaming(place))
        for action in [MachineAction.showSnapshots, .showInFinder, .moveToVolume, .delete, .showActivity] {
            #expect(actions.allows(action), "\(action)")
        }
    }

    @Test func oneHereRunsButIsNeverATemplate() {
        let actions = Self.machine(.here)
        #expect(actions.allows(.start) && actions.allows(.openSettings) && actions.allows(.delete))
        #expect(actions.refusal(of: .makeTemplate) == .roams)
    }

    @Test func itsJobHoldsWhatTouchesItsDisks() {
        let actions = Self.machine(.here, job: true)
        for action in [MachineAction.start, .takeSnapshot, .compactDisk, .moveToVolume, .delete] {
            #expect(actions.refusal(of: action) == .roamJob, "\(action)")
        }
        #expect(actions.allows(.openSettings) && actions.allows(.showSnapshots))
    }

    // A machine whose pointer is gone is osmatesd's to answer.
    @Test func aMissingPointerRefusesNothingHere() {
        #expect(Self.machine(.missing(store: "home")).allows(.start))
        #expect(Self.machine(nil).allows(.makeTemplate))
    }

    @Test func anAwayMachineIsAwayInPlaceOfOff() {
        let parked = MachineCondition(phase: .stopped, origin: .library, roaming: .parked)
        #expect(MachineStatus(parked).phase == .away(.parked))
        let here = MachineCondition(phase: .running, origin: .library, roaming: .here)
        #expect(MachineStatus(here).phase == .running && MachineStatus(here).overlays == [.roamsHere])
        let forkRunning = MachineCondition(phase: .running, origin: .library, roaming: .fork(mac: nil))
        #expect(MachineStatus(forkRunning).phase == .running)
    }

    @Test func thePlaceIsTheKeptPointers() {
        let since = Date(timeIntervalSince1970: 1_800_000_000)
        func place(_ place: RoamingMachineStatus.Place) -> RoamingPlace {
            RoamingPlace(
                RoamingMachineStatus(
                    store: "home", roamingID: "r", machine: "win", place: place, mac: "ab12", macName: "Studio",
                    checkpointAt: since))
        }
        #expect(place(.thisMac) == .here && place(.parked) == .parked && place(.moving) == .arriving)
        #expect(place(.anotherMac) == .elsewhere(mac: "Studio", since: since))
        #expect(place(.fork) == .fork(mac: "Studio"))
        #expect(place(.missing) == .missing(store: "home"))
    }
}
