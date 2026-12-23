import Foundation
import OSMatesApplication
import OSMatesDomain
import Testing

@testable import OSMatesPresentation

// A roaming machine as the app gates and words it, mirroring osmatesd's refusals (ADR-0260 points 10, 12, 17 and 23).
@Suite struct MachineRoamingTests {
    static let away: [RoamingPlace] = [
        .parked, .elsewhere(mac: "Studio", since: .now), .fork(mac: "Studio"), .arriving, .enabling,
        .missing(store: "home"),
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

    // ADR-0260 point 12's `roam move-here`: it brings a machine parked, on another Mac or taken from this copy, and goes
    // on with a move that stopped. A first checkpoint that stopped goes on with Roam Again, and a copy whose store holds
    // no pointer for it has nothing to move.
    @Test func moveHereIsOfferedWhereTheCommandLineMoves() {
        for place in [RoamingPlace.parked, .elsewhere(mac: nil, since: nil), .fork(mac: nil), .arriving] {
            #expect(Self.machine(place).allows(.moveHere), "\(place)")
            #expect(Self.machine(place, job: true).refusal(of: .moveHere) == .roamJob, "\(place)")
        }
        for place in [RoamingPlace.here, .enabling, .missing(store: "home"), .unknown] {
            #expect(Self.machine(place).refusal(of: .moveHere) == .roaming(place), "\(place)")
        }
        #expect(Self.machine(nil).refusal(of: .moveHere) == .notRoaming && Self.machine(nil).allows(.makeTemplate))
    }

    // The Machine menu has the context menu's roaming items, on where the context menu shows them and off elsewhere
    // (ADR-0260 point 23).
    @Test(arguments: away + [.here, .unknown]) func theMachineMenuOffersWhatTheContextMenuShows(_ place: RoamingPlace) {
        let roaming: [MachineAction] = [.checkpoint, .park, .moveHere]
        for actions in [Self.machine(place), Self.machine(place, job: true)] {
            let menu = actions.items(in: .machineMenu).joined().filter { roaming.contains($0.action) }
            let context = actions.items(in: .libraryContextMenu).joined().filter { roaming.contains($0.action) }
            #expect(menu.map(\.action) == roaming, "\(place)")
            #expect(menu.filter(\.isEnabled).map(\.action) == context.map(\.action), "\(place)")
        }
    }

    // Move Here…, from another Mac, and Move to…, to another drive, are never neighbours in either menu.
    @Test(arguments: [RoamingPlace.here, .parked]) func theTwoMovesStandApart(_ place: RoamingPlace) {
        for placement in [ActionPlacement.machineMenu, .libraryContextMenu] {
            let items = Self.machine(place).items(in: placement).joined().map(\.action)
            let here = items.firstIndex(of: .moveHere)
            let there = items.firstIndex(of: .moveToVolume)
            #expect(there != nil && (here != nil || placement == .libraryContextMenu), "\(placement), \(place)")
            if let here, let there {
                #expect(abs(here - there) > 1, "\(placement), \(place): \(items)")
            }
        }
    }

    // `roam disable`, either way, ends roaming only where the disks are the machine's.
    @Test func onlyTheMachinesOwnDisksStopRoaming() {
        let stopping =
            [RoamingPlace.here, .enabling, .parked, .elsewhere(mac: nil, since: nil), .fork(mac: nil)]
            + [.arriving, .missing(store: "home"), .unknown]
        #expect(stopping.filter(\.stopsRoaming) == [.here, .enabling])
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
