import Foundation

public struct ActivityStep: Hashable, Sendable, Identifiable {
    public enum Actor: Hashable, Sendable { case agent, person, osmates, other }

    public enum Action: Hashable, Sendable {
        case look, click, type, useControl, run, readFile, writeFile, copyFile, useClipboard, takeSnapshot, revert
        case power, changeSettings, changeNetwork, startSession, endSession, takeControl, returnControl, ask, answer
        case create, clone, delete, move, signIn
        case other(String)
    }

    public enum Outcome: Hashable, Sendable {
        case done, failed, refused, asked
        case other(String)
    }

    public var id: String
    public var time: Date
    public var sessionID: String?
    public var actor: Actor
    public var actorName: String
    public var action: Action
    // The Mac's words.
    public var title: String
    public var program: String?
    public var outcome: Outcome
    public var problem: MacProblem?

    public init(
        id: String, time: Date, sessionID: String? = nil, actor: Actor, actorName: String, action: Action,
        title: String, program: String? = nil, outcome: Outcome = .done, problem: MacProblem? = nil
    ) {
        self.id = id
        self.time = time
        self.sessionID = sessionID
        self.actor = actor
        self.actorName = actorName
        self.action = action
        self.title = title
        self.program = program
        self.outcome = outcome
        self.problem = problem
    }
}

public struct ActivityPage: Hashable, Sendable {
    // Newest first.
    public var steps: [ActivityStep]
    public var next: String?

    public init(_ steps: [ActivityStep], next: String? = nil) {
        self.steps = steps
        self.next = next
    }
}
