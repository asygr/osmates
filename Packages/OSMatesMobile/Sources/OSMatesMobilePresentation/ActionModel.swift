import Foundation
import OSMatesMobileApplication
import OSMatesMobileDomain
import Observation

// Asks before what can't be undone, sends orders, and holds what a Mac answered. A window and each sheet have their own,
// because an alert belongs to what is in front.
@Observable
public final class ActionModel {
    public struct Request: Hashable, Sendable {
        public var order: MacOrder
        public var macID: String
        // Of the machine.
        public var name: String
        // Kept for every try, so that the Mac does it once.
        var key = OrderKey()

        public init(_ order: MacOrder, on macID: String, name: String) {
            self.order = order
            self.macID = macID
            self.name = name
        }

        // Another order after the person agreed to more.
        func with(_ order: MacOrder) -> Request { Request(order, on: macID, name: name) }
    }

    public struct Question: Hashable, Sendable {
        public enum Topic: Hashable, Sendable {
            case startFromDisk
            case forceStop(ForceStopWarning?)
            case delete(snapshotCount: Int)
            case undoSession(SessionUndo)
            case revert(MachineSnapshot, savesFirst: SavedFirst, problem: MacProblem?, turnsOff: Bool)
            case deleteSnapshot(MachineSnapshot)
            case deleteCreation(isRunning: Bool)
            case newTPM
            // The Mac says what stands still, and for how long.
            case stall(MacProblem)
        }

        public var topic: Topic
        public var request: Request
    }

    public struct Refusal: Hashable, Sendable {
        public var request: Request
        public var failure: MacFailure
    }

    public enum ConfirmingHelp: Hashable, Sendable {
        case noPasscode
        // The Mac has to take this device's new key.
        case allowAgain(macID: String)
    }

    public var question: Question?
    public var refusal: Refusal?
    public var help: ConfirmingHelp?
    public private(set) var isSending = false

    private let app: AppModel
    private let reason: (Request) -> String
    private let isForOneOrder: Bool
    private var unanswered: Request?

    // `reason` says beside Touch ID or the passcode what the person confirms. A sheet is for one order, so one sent again
    // from it after no answer came is still the same.
    public init(app: AppModel, isForOneOrder: Bool = false, reason: @escaping (Request) -> String) {
        self.app = app
        self.isForOneOrder = isForOneOrder
        self.reason = reason
    }

    // MARK: - Machines

    // With a question first when the Mac says that it needs a confirmation.
    public func begin(_ action: MachineAction, of machine: MachineSummary, on macID: String) async {
        let reference = MachineReference(macID: macID, machineID: machine.id)
        func request(_ order: MachineOrder) -> Request {
            Request(.machine(machine.id, order), on: macID, name: machine.name)
        }
        func go(_ order: MachineOrder, _ topic: Question.Topic) async {
            if action.needsConfirmation {
                question = Question(topic: topic, request: request(order))
            } else {
                await perform(request(order))
            }
        }
        switch action.kind {
        case .start: await perform(request(.start))
        case .suspend: await perform(request(.suspend))
        case .resume: await perform(request(.resume))
        case .restart: await perform(request(.restart))
        case .shutDown: await perform(request(.shutDown))
        case .endSession: await perform(request(.endSession))
        case .startFromDisk: await go(.startFromDisk, .startFromDisk)
        case .forceStop:
            // Read now: Windows may have begun to install updates since.
            let details = await read(reference, for: request(.forceStop)) { link throws(MacFailure) in
                try await link.machine(machine.id)
            }
            if let details { await go(.forceStop, .forceStop(details.forceStopWarning)) }
        case .delete:
            let details = await read(reference, for: request(.delete(snapshotCount: 0))) { link throws(MacFailure) in
                try await link.machine(machine.id)
            }
            guard let details else { return }
            let count = details.snapshotCount ?? 0
            await go(.delete(snapshotCount: count), .delete(snapshotCount: count))
        case .undoSession:
            let undo = await read(reference, for: request(.undoSession(snapshotID: ""))) { link throws(MacFailure) in
                try await link.sessionUndo(of: machine.id)
            }
            if let undo { await go(.undoSession(snapshotID: undo.snapshotID), .undoSession(undo)) }
        default: break
        }
    }

    // What the question has to say. Nil once the Mac refused, which is shown.
    private func read<Value: Sendable>(
        _ reference: MachineReference, for request: Request,
        _ body: @Sendable (any MacLink) async throws(MacFailure) -> Value
    ) async -> Value? {
        do throws(MacFailure) {
            return try await app.library.library.read(reference.macID, body)
        } catch {
            show(error, of: request)
            return nil
        }
    }

    // MARK: - Snapshots

    public func revert(
        _ action: MachineAction, of machine: MachineSummary, on macID: String, to snapshot: MachineSnapshot,
        in list: SnapshotList
    ) async {
        let order = MachineOrder.revert(snapshotID: snapshot.id, savesFirst: list.savesFirst)
        await ask(
            .revert(
                snapshot, savesFirst: list.savesFirst, problem: list.savesFirstProblem, turnsOff: list.turnsOff),
            if: action.needsConfirmation, Request(.machine(machine.id, order), on: macID, name: machine.name))
    }

    public func delete(
        _ snapshot: MachineSnapshot, _ action: MachineAction, of machine: MachineSummary, on macID: String
    ) async {
        let order = MachineOrder.deleteSnapshot(snapshot.id, acceptsStall: false)
        await ask(
            .deleteSnapshot(snapshot), if: action.needsConfirmation,
            Request(.machine(machine.id, order), on: macID, name: machine.name))
    }

    public func delete(_ creation: Creation, on macID: String) {
        let isRunning = creation.state != .stopped
        question = Question(
            topic: .deleteCreation(isRunning: isRunning),
            request: Request(.deleteCreation(creation.id, wasRunning: isRunning), on: macID, name: creation.name))
    }

    private func ask(_ topic: Question.Topic, if isNeeded: Bool, _ request: Request) async {
        if isNeeded {
            question = Question(topic: topic, request: request)
        } else {
            await perform(request)
        }
    }

    // MARK: - Sending

    // Nil when it wasn't done. Why is in `refusal`, `question` or `help`, or the person cancelled.
    @discardableResult
    public func perform(_ request: Request) async -> OrderAnswer? {
        let library = app.library
        var request = request
        if isForOneOrder, let unanswered, unanswered.order == request.order, unanswered.macID == request.macID {
            request = unanswered
        }
        guard library.beginSending(request) else { return nil }
        isSending = true
        defer {
            isSending = false
            library.endSending(request)
        }
        do throws(MacFailure) {
            let answer = try await library.library.carryOut(
                request.order, on: request.macID, key: request.key, reason: reason(request))
            unanswered = nil
            return answer
        } catch {
            unanswered = error.isWithoutAnswer ? request : nil
            show(error, of: request)
            return nil
        }
    }

    public func show(_ failure: MacFailure, of request: Request) {
        switch failure {
        case .keys(.cancelled): break
        case .cannotConfirm: needsHelp(with: request.macID)
        case .refused(let problem):
            if let more = request.agreeing(to: problem) {
                question = Question(topic: more.topic, request: request.with(more.order))
            } else {
                refusal = Refusal(request: request, failure: failure)
            }
        default: refusal = Refusal(request: request, failure: failure)
        }
    }

    public func needsHelp(with macID: String) { help = app.hasPasscode() ? .allowAgain(macID: macID) : .noPasscode }
}

extension ActionModel.Request {
    // What the person can agree to so that the Mac does it after all.
    fileprivate func agreeing(to problem: MacProblem) -> (topic: ActionModel.Question.Topic, order: MacOrder)? {
        guard case .machine(let id, let order) = order else { return nil }
        switch (problem.code, order) {
        case (MacProblem.newTPMNeeded, .clone(var clone)) where !clone.replacesTPM:
            clone.replacesTPM = true
            return (.newTPM, .machine(id, .clone(clone)))
        case (MacProblem.diskFragmented, .clone(var clone)) where !clone.acceptsStall:
            clone.acceptsStall = true
            return (.stall(problem), .machine(id, .clone(clone)))
        case (MacProblem.diskFragmented, .takeSnapshot(let name, let includesMemory, acceptsStall: false)):
            return (
                .stall(problem),
                .machine(id, .takeSnapshot(name: name, includesMemory: includesMemory, acceptsStall: true))
            )
        case (MacProblem.diskFragmented, .deleteSnapshot(let snapshot, acceptsStall: false)):
            return (.stall(problem), .machine(id, .deleteSnapshot(snapshot, acceptsStall: true)))
        default: return nil
        }
    }
}
