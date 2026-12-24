import Foundation
import OSMatesDomain

// Devices' views of the machine in its worker (docs/remote-protocol.md section 5.1): their count and end, and the way
// of their input to the machine. An agent's use of the machine is not cut by their input; it is left out until somebody
// takes control.
struct RunnerScreen: Sendable {
    let screen: any MachineScreen
    let viewer: String
    let openedAt = ContinuousClock.now
    // The viewer has the socket, which it takes within the ticket's time.
    var isOpen = false
    var lastPoint: DisplayPoint?
}

extension VirtualMachineRunner {
    public static let maximumViews = 2

    public var viewCount: Int { screens.count }

    // osmatesd checked the device and counted the views; the worker checks the machine again, since it may have
    // stopped meanwhile. The socket's other end goes back to osmatesd, which hands it to the helper.
    public func openView(_ view: UUID, viewer: String) async throws -> FileHandle {
        let name = machineName
        guard let machine, await machine.isRunning, state == .running || state == .paused else {
            throw ServiceError.remoteViewUnavailable(machine: name, reason: .notRunning)
        }
        guard assignment?.spec.display != nil else {
            throw ServiceError.remoteViewUnavailable(machine: name, reason: .noDisplay)
        }
        guard screens[view] == nil, viewCount < Self.maximumViews else {
            throw ServiceError.remoteViewUnavailable(machine: name, reason: .tooManyViews)
        }
        guard let screenHost, let screenChannels else {
            throw ServiceError.controlFailed("This worker serves no screens.")
        }
        let source = try await machine.viewSource()
        let sound = await machine.soundFeed()
        let pair: (local: any ViewChannel, remote: FileHandle)
        do {
            pair = try screenChannels()
        } catch {
            throw ServiceError.controlFailed("A socket pair could not be made: \(error)")
        }
        do {
            let screen = try await screenHost.open(
                view, source: source, sound: sound, channel: pair.local, machine: self)
            // Another view or the machine's end can come while it opens.
            guard viewCount < Self.maximumViews else {
                await screen.end(.closed)
                throw ServiceError.remoteViewUnavailable(machine: name, reason: .tooManyViews)
            }
            guard self.machine != nil else {
                await screen.end(.machineStopped)
                throw ServiceError.remoteViewUnavailable(machine: name, reason: .notRunning)
            }
            screens[view] = RunnerScreen(screen: screen, viewer: viewer)
            log("A screen for \(viewer) opened (\(viewCount) of \(Self.maximumViews))")
        } catch {
            pair.local.close()
            throw error
        }
        return pair.remote
    }

    private func publishViewers() {
        let viewers = screens.values.filter(\.isOpen).sorted { $0.openedAt < $1.openedAt }.map(\.viewer)
        publish { $0.viewers = viewers }
    }

    func endScreens(_ end: RemoteViewEnd) async {
        for (view, entry) in screens {
            entry.screen.gate.close()
            await entry.screen.end(end)
            await screenEnded(view, end)
        }
    }

    func showChangeInScreens() {
        for entry in screens.values {
            Task { await entry.screen.machineChanged() }
        }
    }

    private var agentDrives: Bool { control.map { !$0.isPaused } ?? false }

    private func letGo(of view: UUID, at lastPoint: DisplayPoint?) async {
        let caller = InputCaller.view(view)
        await withInputTurn {
            shortcutKeys[caller] = nil
            let place = lastPoint ?? pointer ?? DisplayPoint(x: 0, y: 0)
            for release in heldByCallers.end(caller).releases(at: place) {
                try? await send([await fitted(release)])
            }
        }
        await withInputTurn {
            guard mouseButtons[caller] != nil else { return }
            let report = withEveryButton(MouseReport(), of: caller)
            try? await withRunningMachine { try await $0.perform(.mouse(report)) }
        }
    }

    // A release goes while the machine is paused and while an agent uses it, so nothing stays pressed (ADR-0046).
    private func performRelease(_ body: () async throws -> Void) async throws {
        try await withInputTurn(body)
    }

    // Nothing is held for a view that has ended: what it held is let go only once.
    private func performPress(of view: UUID, _ body: () async throws -> Void) async throws {
        try await withInputTurnWhileRunning {
            guard !agentDrives, screens[view] != nil else { return }
            lastPersonInput = .now
            try await body()
        }
    }

    private func give(
        _ action: InputAction, on frame: FrameID?, of view: UUID, before deadline: InputDeadline
    ) async throws {
        let caller = InputCaller.view(view)
        // An up of what the view doesn't hold would lift another caller's.
        switch action {
        case .keyUp(let key) where !heldByCallers.keys(heldBy: caller).contains(key): return
        case .buttonUp(let button, _) where !heldByCallers.holds(button, by: caller): return
        case .keyUp, .buttonUp:
            return try await performRelease {
                let action = await fitted(action)
                try await inputMachine().performViewInput([action], shown: nil, deadline: deadline)
                noteScreenInput(action, of: view)
            }
        default: break
        }
        let layout = await guestLayout(for: [action], by: caller)
        try await performPress(of: view) {
            let actions = try mapped([action], on: layout, by: caller)
            for action in actions { heldByCallers.note(action, by: caller) }
            try await inputMachine().performViewInput(actions, shown: frame, deadline: deadline)
            if let point = actions.last?.points.last {
                pointer = point
                screens[view]?.lastPoint = point
            }
        }
    }

    private func noteScreenInput(_ action: InputAction, of view: UUID) {
        heldByCallers.note(action, by: .view(view))
        if let point = action.points.last {
            pointer = point
            screens[view]?.lastPoint = point
        }
    }

    private func give(_ report: MouseReport, of view: UUID, before deadline: InputDeadline) async throws {
        let caller = InputCaller.view(view)
        let held = mouseButtons[caller] ?? []
        let isRelease =
            !report.moves && !report.turnsTheWheel && report.buttons.isSubset(of: held) && report.buttons != held
        guard isRelease else {
            return try await performPress(of: view) {
                let shared = withEveryButton(report, of: caller)
                try await inputMachine().performViewPointer(shared, deadline: deadline)
                if report.moves { pointer = nil }
            }
        }
        try await performRelease {
            guard screens[view] != nil else { return }
            let shared = withEveryButton(report, of: caller)
            try await inputMachine().perform(.mouse(shared))
        }
    }

    // Not through withRunningMachine, which words an expiry as a failed control.
    private func inputMachine() async throws -> any RunningMachine {
        guard let machine, await machine.isRunning else { throw ServiceError.workerNotReady(machineName) }
        return machine
    }
}

extension VirtualMachineRunner: ScreenMachine {
    public func screenState() async -> ScreenState {
        guard let machine, let shown = try? await machine.displayState() else {
            return ScreenState(displays: [], takesInput: false)
        }
        let takesRelativePointer = await machine.takesRelativePointer
        let scrollStep = await machine.scrollStep
        let showsPointer = await machine.viewsShowPointer
        return ScreenState(
            displays: [
                ScreenState.Display(
                    index: 0, width: shown.width, height: shown.height, frame: shown.frame,
                    isResizing: shown.isResizing)
            ], takesInput: pauseReason == nil && !agentDrives, takesRelativePointer: takesRelativePointer,
            scrollStep: scrollStep, showsPointer: showsPointer)
    }

    public func take(_ step: ScreenStep, of view: UUID, before deadline: InputDeadline) async -> Bool {
        guard screens[view] != nil else { return true }
        do {
            switch step {
            case .action(let action, let frame): try await give(action, on: frame, of: view, before: deadline)
            case .mouse(let report): try await give(report, of: view, before: deadline)
            }
        } catch InputError.inputExpired {
            // A closed gate's view ends by itself.
            return !deadline.gate.isOpen
        } catch {
            log("A screen's input was not sent: \(error)")
        }
        return true
    }

    public func screenOpened(_ view: UUID) async {
        screens[view]?.isOpen = true
        publishViewers()
    }

    public func screenEnded(_ view: UUID, _ end: RemoteViewEnd) async {
        guard let ended = screens.removeValue(forKey: view) else { return }
        ended.screen.gate.close()
        publishViewers()
        log("A screen ended: \(end.rawValue)")
        let (id, worker, coordinator) = (id, worker, coordinator)
        Task {
            try? await coordinator.remoteViewEnded(view, end, worker: worker, for: id)
            await self.letGo(of: view, at: ended.lastPoint)
        }
    }
}
