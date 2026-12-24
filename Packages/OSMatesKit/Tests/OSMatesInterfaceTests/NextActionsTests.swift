import Foundation
import OSMatesApplication
import OSMatesDomain
import OSMatesPresentation
import Testing

@testable import OSMatesInterface

// The machine page's buttons (ADR-0257): what a failure says to do leads, and Start stays beside a start that leaves
// something out.
@MainActor
struct NextActionsTests {
    private static func entry(_ state: VirtualMachineState) -> LibraryEntry {
        LibraryEntry.items(
            from: LibraryListing(machines: [LibraryFixtures.machine("dev", .linux, state)], creations: []),
            templates: [])[0]
    }

    private static func next(_ entry: LibraryEntry) -> NextActions {
        let ssh = MachineOverviewFacts.SSH(command: "ssh dev", hostName: "dev", byName: true)
        return NextActions(MachineOverviewFacts(entry: entry, ssh: ssh), offers: { _, _ in true })
    }

    private static func failed(_ action: RecoveryAction) -> LibraryEntry {
        var entry = entry(.failed)
        entry.failure = Explanation(problem: "It did not start.", actions: [action])
        return entry
    }

    @Test func keepsStartBesideAStartWithoutTheNetwork() {
        let action = RecoveryAction.start(machine: "dev", withoutNetwork: true, queue: false)
        let next = Self.next(Self.failed(action))
        #expect(next.prominent == .recovery(action))
        #expect(next.others.map(\.action).contains(.start))
    }

    @Test func showsOneStartWhenTheFailureOffersTheSame() {
        let action = RecoveryAction.start(machine: "dev", withoutNetwork: false, queue: false)
        let next = Self.next(Self.failed(action))
        #expect(next.prominent == .recovery(action))
        #expect(!next.others.map(\.action).contains(.start))
    }

    @Test func offersNoStartWhileTheMachineMoves() {
        var entry = Self.failed(.start(machine: "dev", withoutNetwork: true, queue: false))
        entry.move = LibraryEntry.Export(job: JobID())
        #expect(Self.next(entry).recoveries.isEmpty)
        if case .recovery = Self.next(entry).prominent { Issue.record("a start that cannot run") }
    }

    @Test func resumesOnlyMemoryThatCanBeRead() {
        var entry = Self.entry(.suspended)
        entry.state = .suspended(
            Suspension(savedAt: .now, hostBuild: nil, bytes: 1, flushed: true, networkPath: .direct), nil)
        let readable = Self.next(entry)
        #expect(readable.prominent.map(Self.action) == .resume && readable.startsFromDisk)

        entry.state = .suspended(nil, "suspension.json is damaged.")
        entry.failure = Explanation(problem: "Its memory can't be read.", actions: [.startFromDisk(machine: "dev")])
        let unreadable = Self.next(entry)
        #expect(unreadable.prominent.map(Self.action) != .resume)
        #expect(!unreadable.others.map(\.action).contains(.resume))
        #expect(unreadable.recoveries == [.startFromDisk(machine: "dev")] && !unreadable.startsFromDisk)
    }

    private static func action(_ prominent: NextActions.Prominent) -> MachineAction? {
        if case .action(let item) = prominent { item.action } else { nil }
    }
}
