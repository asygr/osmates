import Foundation
import OSMatesMobileApplication
import OSMatesMobileDomain
import Observation

@Observable
public final class ActivityModel {
    public enum Page: Hashable, Sendable {
        case loading, shown
        case failed(MacFailure)
    }

    // What one agent did in one session, or what was done apart from one.
    public struct Group: Hashable, Sendable, Identifiable {
        public var id: String
        // Nil for what no agent did.
        public var agent: String?
        public var steps: [ActivityStep]
    }

    public let reference: MachineReference
    public private(set) var page = Page.loading
    public private(set) var steps: [ActivityStep] = []
    public private(set) var hasMore = false
    // Nil shows everybody.
    public var actor: ActivityStep.Actor?
    private var next: String?
    private let library: LibraryModel

    public init(_ reference: MachineReference, in library: LibraryModel) {
        self.reference = reference
        self.library = library
    }

    // Steps that follow each other in one session stand together.
    public var groups: [Group] {
        var groups: [Group] = []
        for step in steps {
            let agent = step.actor == .agent ? step.actorName : nil
            if let last = groups.last, last.agent == agent, last.steps.last?.sessionID == step.sessionID {
                groups[groups.count - 1].steps.append(step)
            } else {
                groups.append(Group(id: step.id, agent: agent, steps: [step]))
            }
        }
        return groups
    }

    public func read() async {
        let actor = actor
        do throws(MacFailure) {
            let first = try await read(actor, after: nil)
            guard actor == self.actor else { return }
            (steps, next) = (first.steps, first.next)
            hasMore = next != nil
            page = .shown
        } catch {
            if !Task.isCancelled, steps.isEmpty { page = .failed(error) }
        }
    }

    public func readMore() async {
        guard let next else { return }
        let actor = actor
        guard let more = try? await read(actor, after: next), actor == self.actor, self.next == next else { return }
        steps += more.steps.filter { step in !steps.contains { $0.id == step.id } }
        self.next = more.next
        hasMore = more.next != nil
    }

    private func read(
        _ actor: ActivityStep.Actor?, after cursor: String?
    ) async throws(MacFailure) -> ActivityPage {
        try await library.library.read(reference.macID) { [id = reference.machineID] link throws(MacFailure) in
            try await link.activity(of: id, by: actor, after: cursor)
        }
    }
}
