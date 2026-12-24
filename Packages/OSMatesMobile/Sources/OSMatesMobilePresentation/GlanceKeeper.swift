import Foundation
import OSMatesMobileApplication
import OSMatesMobileDomain

// Writes what the widgets show, as often as they have something new to show.
public final class GlanceKeeper {
    // The time of a read alone is worth a reload this often.
    private static let shortestAge: TimeInterval = 60

    private let store: any GlanceStore
    private let clock: () -> Date
    private let written: () -> Void
    private var last: Glance?
    private var writing: Task<Void, Never>?

    // `written` tells the system to draw the widgets anew.
    public init(store: any GlanceStore, clock: @escaping () -> Date = { .now }, written: @escaping () -> Void) {
        self.store = store
        self.clock = clock
        self.written = written
    }

    func show(_ library: LibraryModel) async {
        guard case .macs(let macs) = library.contents else { return }
        let now = clock()
        let new = Glance(
            macs: macs.map { Glance.Mac($0, at: now) }, questions: library.questions.waiting.map { .init($0) })
        guard last.map({ new.isNews(after: $0, by: Self.shortestAge) }) ?? true else { return }
        last = new
        writing = Task { [store, written, earlier = writing] in
            await earlier?.value
            // Tried again with the next change.
            guard (try? await store.save(new)) != nil else { return }
            written()
        }
        await writing?.value
    }
}

extension Glance {
    fileprivate func isNews(after old: Glance, by age: TimeInterval) -> Bool {
        func timeless(_ glance: Glance) -> Glance {
            var glance = glance
            for index in glance.macs.indices { glance.macs[index].readAt = nil }
            return glance
        }
        guard timeless(self) == timeless(old) else { return true }
        return zip(macs, old.macs).contains { new, old in
            guard let time = new.readAt else { return false }
            return old.readAt.map { time.timeIntervalSince($0) >= age } ?? true
        }
    }
}

extension Glance.Mac {
    // A connected Mac says every change, so what it said last holds now.
    init(_ snapshot: MacSnapshot, at now: Date) {
        self.init(
            id: snapshot.id, name: snapshot.mac.name, readAt: snapshot.isCurrent ? now : snapshot.readAt,
            machines: (snapshot.machines ?? []).filter { !$0.isTemplate }.map { machine in
                Glance.Machine(
                    id: machine.id, name: machine.name, state: machine.state,
                    agent: machine.agent.flatMap { $0.isPaused ? nil : $0.name })
            })
    }
}
