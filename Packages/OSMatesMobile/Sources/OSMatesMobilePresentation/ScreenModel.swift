import OSMatesMobileApplication
import OSMatesMobileDomain
import OSMatesScreenViewer
import OSMatesScreenWire
import Observation

// A machine's screen: the view of it, who controls the machine, and its clipboard.
@Observable
public final class ScreenModel {
    // What stands over the picture, or in its place.
    public enum Cover: Hashable, Sendable {
        case connecting
        // Over the last picture.
        case reconnecting, stalled
        // Nil for a reason of a later version.
        case noPicture(NoPicture?)
        case mac(MacNotice)
        case machineOff(MachineSummary?)
        case machineGone
        case tooManyViewers
        // The Mac and this app don't understand each other.
        case ended

        // Trying again by hand can help.
        public var canRetry: Bool {
            switch self {
            case .mac(let notice): notice.action == .tryAgain
            case .tooManyViewers, .ended: true
            // It stopped and runs again, which the list can miss.
            case .machineOff(let summary): summary?.state.hasScreen == true
            case .connecting, .reconnecting, .stalled, .noPicture, .machineGone: false
            }
        }

        // The machine has a screen, also one without a picture now.
        public var hasScreen: Bool { if case .noPicture = self { true } else { isWatchable } }

        // There is a picture, or it comes by itself.
        public var isWatchable: Bool {
            switch self {
            case .connecting, .reconnecting, .stalled: true
            case .noPicture, .mac, .machineOff, .machineGone, .tooManyViewers, .ended: false
            }
        }
    }

    // Something that just happened, said for a few seconds.
    public enum Notice: Hashable, Sendable {
        // The agent has it, or somebody at the Mac does.
        case controlEnded(agent: String?)
        case inputLost
        case copied
        case pasted
        case failed(MacFailure)
    }

    // What makes another try worth it.
    public struct Wake: Hashable, Sendable {
        var connection: Int?
        public var isConnected: Bool
        var state: MachineState?
    }

    public let reference: MachineReference
    public let viewer: ScreenViewer
    public private(set) var details: MachineDetails?
    public var notice: Notice?
    // Taking or returning control is under way.
    public private(set) var isChangingControl = false
    // Keys of the row over the keyboard that wait for the next one.
    public private(set) var modifiers: [UInt16] = []

    private let library: LibraryModel
    private let failure: OpenFailure
    private var typed = TypedText()

    public init(
        _ reference: MachineReference, in library: LibraryModel, renderer: any ScreenRendering,
        sound: any SoundPlaying
    ) {
        self.reference = reference
        self.library = library
        let failure = OpenFailure()
        self.failure = failure
        viewer = ScreenViewer(renderer: renderer, sound: sound) {
            [library = library.library] () throws(ScreenViewer.OpenFailure) in
            do throws(MacFailure) {
                let channel = try await library.read(reference.macID) { link throws(MacFailure) in
                    try await link.openScreen(of: reference.machineID)
                }
                await failure.set(nil)
                return channel
            } catch {
                await failure.set(error)
                throw error.isWorthAnotherTry ? .passing : .final
            }
        }
    }

    // Why the last try to open the view failed.
    @Observable final class OpenFailure {
        private(set) var last: MacFailure?
        func set(_ failure: MacFailure?) { if last != failure { last = failure } }
    }

    // MARK: - What to show

    private var mac: MacSnapshot? { library.mac(reference.macID) }

    public var summary: MachineSummary? {
        mac?.machines?.first { $0.id == reference.machineID } ?? details?.summary
    }

    public var agent: AgentHold? { summary?.agent }
    public var system: GuestSystem { summary?.system ?? .other }
    public var isInControl: Bool { viewer.hasControl }
    // False also while the Mac doesn't answer.
    public var takesInput: Bool { viewer.takesInput }
    public var hasScreen: Bool { cover?.hasScreen != false }
    public var isWatching: Bool { viewer.phase != .paused && cover?.isWatchable != false }
    public var canTakeControl: Bool { agent?.isPaused == false && isReachable }
    public var canReturnControl: Bool { agent?.isPaused == true && isReachable }
    public var canCopy: Bool { isReachable }
    // The Mac may still have to close the view of a machine that is off or gone.
    private var isReachable: Bool {
        viewer.phase == .live && summary?.state.isOn == true && cover != .machineGone
    }

    public var cover: Cover? {
        if library.macIDs?.contains(reference.macID) == false { return .machineGone }
        if let mac, mac.isCurrent, mac.machines?.contains(where: { $0.id == reference.machineID }) == false {
            return .machineGone
        }
        switch viewer.phase {
        case .ended(let ending): return cover(of: ending)
        case .paused: return viewer.hasPicture ? nil : .connecting
        case .connecting, .waiting:
            if let notice = notice(of: mac?.state.failure) { return .mac(notice) }
            return viewer.hasPicture ? .reconnecting : .connecting
        case .live:
            if viewer.isStalled { return .stalled }
            if viewer.noPicture != 0 { return .noPicture(NoPicture(rawValue: viewer.noPicture)) }
            return viewer.hasPicture ? nil : .connecting
        }
    }

    private func notice(of failure: MacFailure?) -> MacNotice? {
        guard let failure, let mac else { return nil }
        return MacNotice(failure, mac: mac.mac)
    }

    private func cover(of ending: ScreenViewer.Ending) -> Cover {
        switch ending {
        case .machineStopped: .machineOff(summary)
        case .deviceRemoved: .mac(.removed)
        case .tooManyViewers: .tooManyViewers
        case .malformed: .ended
        case .notOpened:
            switch failure.last {
            case .refused(let problem) where problem.code == MacProblem.machineNotRunning: .machineOff(summary)
            case .refused(let problem) where problem.code == MacProblem.tooManyViews: .tooManyViewers
            case .refused(let problem) where problem.code == MacProblem.noDisplay: .noPicture(.noDisplay)
            case .refused(let problem) where problem.code == MacProblem.noSuchMachine: .machineGone
            case let failure: notice(of: failure).map { .mac($0) } ?? .ended
            }
        }
    }

    // MARK: - Life

    public var wake: Wake {
        Wake(
            connection: mac?.connection, isConnected: mac?.state.isConnected == true,
            state: summary?.state)
    }

    // The Mac is there again, or the machine was started.
    public func didWake() {
        guard wake.isConnected else { return }
        if case .machineOff = cover {
            if wake.state?.hasScreen == true { viewer.start() }
        } else {
            viewer.retry()
        }
    }

    public func retry() {
        Task { [library, macID = reference.macID, isConnected = wake.isConnected] in
            if !isConnected { await library.retry(macID) }
        }
        viewer.start()
    }

    // The key combinations, which can change with the machine's system.
    public func readDetails() async {
        details =
            (try? await library.library.read(reference.macID) { [id = reference.machineID] link throws(MacFailure) in
                try await link.machine(id)
            }) ?? details
    }

    // MARK: - Control

    public func takeControl() async {
        await changeControl { [id = reference.machineID] link throws(MacFailure) in try await link.takeControl(of: id) }
    }

    // Nothing the person does from here on reaches the machine.
    public func returnControl() async {
        guard !isChangingControl else { return }
        viewer.stopInput()
        modifiers = []
        let didReturn = await changeControl { [id = reference.machineID] link throws(MacFailure) in
            try await link.returnControl(of: id)
        }
        if !didReturn { viewer.resumeInput() }
    }

    @discardableResult
    private func changeControl(
        _ change: @Sendable (any MacLink) async throws(MacFailure) -> Void
    ) async -> Bool {
        guard !isChangingControl else { return false }
        isChangingControl = true
        defer { isChangingControl = false }
        do throws(MacFailure) {
            try await library.library.read(reference.macID, change)
            return true
        } catch {
            notice = .failed(error)
            return false
        }
    }

    // Says it when control went without this person returning it.
    public func controlChanged(to isInControl: Bool) {
        guard !isInControl else { return }
        modifiers = []
        guard viewer.phase == .live, !isChangingControl, !viewer.isInputStopped else { return }
        notice = .controlEnded(agent: agent?.name)
    }

    public func inputWasLost() {
        guard viewer.didLoseInput else { return }
        viewer.didLoseInput = false
        notice = .inputLost
    }

    // MARK: - Keys

    public func toggle(_ modifier: UInt16) {
        if let index = modifiers.firstIndex(of: modifier) {
            modifiers.remove(at: index)
        } else {
            modifiers.append(modifier)
        }
    }

    // A key of the row over the keyboard.
    public func tap(_ usage: UInt16) {
        guard takesInput else { return }
        viewer.press(modifiers + [usage])
        modifiers = []
    }

    public func send(_ combination: MachineDetails.KeyCombination) { viewer.press(combination.usages) }

    // The hidden field's text as the keyboard left it. True once the field has to start empty again.
    public func fieldChanged(to text: String) -> Bool {
        guard takesInput else {
            if isInControl { notice = .inputLost }
            return true
        }
        let inputs = typed.change(to: text)
        // A letter after Control is a key of a shortcut, and no text.
        if !modifiers.isEmpty, case .text(let text)? = inputs.last, text.count == 1,
            let keys = text.first.flatMap(KeyUsage.keys(for:))
        {
            viewer.press(modifiers + keys)
            modifiers = []
            return true
        }
        if !modifiers.isEmpty, case .key(let usage, _)? = inputs.last {
            tap(usage)
            return true
        }
        viewer.type(inputs)
        return typed.isDone
    }

    public func fieldWasEmptied() { typed.reset() }

    // MARK: - Clipboard

    // Puts the text on the machine's clipboard, and into what the person works in where that is one shortcut.
    public func paste(_ text: String) async {
        guard takesInput else { return }
        do throws(MacFailure) {
            try await library.library.read(reference.macID) { [id = reference.machineID] link throws(MacFailure) in
                try await link.setClipboard(of: id, to: text)
            }
            guard isInControl else { return }
            guard takesInput else {
                notice = .pasted
                return
            }
            switch system {
            case .macOS: viewer.press([KeyUsage.command, 0x19])
            case .windows: viewer.press([KeyUsage.control, 0x19])
            // A terminal takes other keys than the rest of a desktop.
            case .linux, .freeBSD, .other: notice = .pasted
            }
        } catch {
            notice = .failed(error)
        }
    }

    public func copy() async -> String? {
        do throws(MacFailure) {
            let text = try await library.library.read(reference.macID) {
                [id = reference.machineID] link throws(MacFailure) in try await link.clipboard(of: id)
            }
            notice = .copied
            return text
        } catch {
            notice = .failed(error)
            return nil
        }
    }
}

extension MacFailure {
    // Without the person.
    fileprivate var isWorthAnotherTry: Bool {
        switch self {
        case .refused(let problem): problem.code == MacProblem.serviceUnavailable
        case .removed, .macTooOld, .appTooOld, .keys, .cannotConfirm: false
        case .noNetwork, .localNetworkDenied, .unreachable, .otherComputer, .endedAfterKey, .maybeRemoved: true
        }
    }
}
