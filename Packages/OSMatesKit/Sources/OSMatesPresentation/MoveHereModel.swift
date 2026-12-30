import Foundation
import OSMatesApplication
import OSMatesDomain

// File > Move Machine Here…: the machines of this Mac's stores that aren't here, by store, and the move or the download
// ahead of the one chosen. Both go on when the sheet closes, and a failure after that is the library's to say
// (ADR-0260 point 23).
@MainActor
@Observable
public final class MoveHereModel: Identifiable {
    public let library: LibraryModel
    public var selection: String? {
        didSet {
            guard selection != oldValue else { return }
            problem = nil
            name = chosen?.storedName ?? chosen?.name ?? ""
        }
    }
    // For a machine the library doesn't have: the bundle's name and volume.
    public var name = ""
    public var volume: MachineVolume.ID?
    public var volumes: [MachineVolume] { library.volumes.filter(\.isAttached) }
    // The roamingID of the move or download ahead this sheet started.
    public private(set) var running: String?
    public private(set) var problem: (any Error)?
    public private(set) var isDone = false
    @ObservationIgnored public var isShown = true

    public init(library: LibraryModel) {
        self.library = library
        let selected = library.selectedItem?.configuration?.roamingStatus
        if let selected, library.awayMachines.contains(where: { $0.roamingID == selected.roamingID }) {
            selection = selected.roamingID
        }
    }

    public var machines: [RoamingMachineStatus] {
        library.awayMachines
    }

    public var stores: [String] {
        var seen: Set<String> = []
        return machines.map(\.store).filter { seen.insert($0).inserted }
    }

    public var isLoading: Bool {
        library.roamingMachines == nil && library.roamingProblem == nil
    }

    public var hasStores: Bool {
        (library.status?.roaming?.stores ?? 0) > 0 || !(library.roamingMachines ?? []).isEmpty
    }

    public var chosen: RoamingMachineStatus? {
        machines.first { $0.roamingID == selection }
    }

    public var needsBundle: Bool {
        chosen.map { $0.machine == nil } ?? false
    }

    public var isNameTaken: Bool {
        needsBundle && library.items.contains { $0.name == name }
    }

    // Another Mac has it, or its pointer doesn't verify: the move asks first.
    public var isElsewhere: Bool {
        chosen.map { $0.place == .anotherMac || $0.place == .fork || $0.unverified != nil } ?? false
    }

    // A download ahead reads the checkpoint the pointer names, so only one that verifies.
    public var canDownloadAhead: Bool {
        chosen.map { $0.place == .anotherMac && $0.unverified == nil } ?? false
    }

    // A roam job of the chosen machine runs, started here or elsewhere.
    public var isChosenHeld: Bool {
        chosen.map { library.roamJob(roamingID: $0.roamingID) != nil } ?? false
    }

    public var canMove: Bool {
        chosen != nil && running == nil && !isChosenHeld && !(needsBundle && (name.isEmpty || isNameTaken))
    }

    public var job: LibraryEntry.RoamJob? {
        running.flatMap { library.arrivals[$0] }
    }

    public func load() async {
        await library.refreshRoaming(now: true)
    }

    public func moveHere(asking: LibraryModel.ForcedMoveQuestion) async {
        guard canMove, let chosen else { return }
        running = chosen.roamingID
        problem = nil
        let volume = needsBundle ? volumeID : nil
        let outcome = await library.moveHere(chosen, name: needsBundle ? name : nil, volume: volume, asking: asking)
        running = nil
        switch outcome {
        case .moved:
            isDone = true
            library.selection = library.items.first { $0.configuration?.roaming?.roamingID == chosen.roamingID }?.id
        case .stopped: break
        case .failed(let error): fail(error, .moveHere, chosen)
        }
    }

    public func downloadAhead() async {
        guard let chosen, running == nil, !isChosenHeld else { return }
        running = chosen.roamingID
        problem = nil
        let error = await library.prefetch(chosen)
        running = nil
        if let error {
            fail(error, .prefetch, chosen)
        }
    }

    public func stop() async {
        guard let running else { return }
        await library.cancelArrival(running)
    }

    // The startup volume until another is picked, and again once that one is ejected.
    public var chosenVolume: MachineVolume? {
        volumes.first { $0.id == volume && $0.refusal == nil } ?? volumes.first(where: \.isStartup)
    }

    private var volumeID: String? {
        chosenVolume.flatMap { $0.isStartup ? nil : $0.id }
    }

    private func fail(_ error: any Error, _ action: LibraryModel.Action, _ status: RoamingMachineStatus) {
        if isShown {
            problem = error
        } else {
            library.report(action, machine: status.name, error: error)
        }
    }
}
