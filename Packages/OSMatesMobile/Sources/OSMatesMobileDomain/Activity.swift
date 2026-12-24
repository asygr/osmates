import Foundation

public struct ActivityStep: Hashable, Sendable, Identifiable {
    public enum Actor: Hashable, Sendable { case agent, person, osmates, other }

    public enum Action: Hashable, Sendable {
        case look, click, type, useControl, run, readFile, writeFile, copyFile, useClipboard, takeSnapshot, revert
        case power, changeSettings, changeNetwork, startSession, endSession, takeControl, returnControl, ask, answer
        case create, clone, delete, move, signIn
        case other(String)
    }

    public enum Event: String, Hashable, Sendable, CaseIterable {
        case readAboutMachine, lookedAtScreen, searchedScreen, readControls, openedScreen, usedControl, usedInput,
            typedText
        case ranProgram, ranProgramInCopy, openedTerminal, readFile, receivedFile, wroteFile, sentFile
        case copiedFromMac, copiedToMac, copiedFiles, copiedWorkspace, tookWorkspaceChanges, exportedDisk
        case sentToRegistry, readClipboard, wroteClipboard, copiedThroughClipboard, tookSnapshot, reverted
        case undidSession, deletedSnapshot, changedSnapshot, renamedSnapshot, keptSnapshot, releasedSnapshot
        case started, startedFromDisk, suspended, resumed, paused, restarted, stopped, shutDown, forcedToStop
        case renamed, changedSettings, grewDisk, compactedDisk, resizedDisplay, showedAppsOnly, attachedUSB
        case detachedUSB, updatedMacOS, updatedFirmware, acceptedHostKeys, changedForwards, changedNetwork
        case changedNetworkAccess, isolated, startedSession, releasedSession, endedSession, tookControl
        case returnedControl, answeredQuestion, created, continuedCreation, madeAsCopy, cloned, deleted
        case signedIn, movedToVolume, movedThroughStore, movedToMac, takenBack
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
    // Nil for one of a newer Mac, whose title says it.
    public var event: Event?
    public var title: String
    public var program: String?
    public var outcome: Outcome
    public var problem: MacProblem?

    public init(
        id: String, time: Date, sessionID: String? = nil, actor: Actor, actorName: String, action: Action,
        event: Event? = nil, title: String, program: String? = nil, outcome: Outcome = .done, problem: MacProblem? = nil
    ) {
        self.id = id
        self.time = time
        self.sessionID = sessionID
        self.actor = actor
        self.actorName = actorName
        self.action = action
        self.event = event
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
