import Foundation
import OSMatesDomain
import OSMatesExpectations
import OSMatesTesting
import Synchronization
import Testing

@testable import OSMatesApplication

// A device's screen in the runner: its place among the views, its input beside the person's and the agent's, and its
// end (docs/remote-protocol.md section 5.1).
@Suite(.timeLimit(.minutes(1))) struct RunnerScreensTests {
    private final class Host: ScreenHosting {
        final class Screen: MachineScreen {
            let gate = ViewInputGate()
            let view: UUID
            let machine: any ScreenMachine
            let state = Mutex((changes: 0, ends: [RemoteViewEnd]()))

            init(_ view: UUID, _ machine: any ScreenMachine) { (self.view, self.machine) = (view, machine) }
            func machineChanged() async { state.withLock { $0.changes += 1 } }
            func end(_ end: RemoteViewEnd) async {
                gate.close()
                state.withLock { $0.ends.append(end) }
            }

            func take(_ step: ScreenStep, within time: Duration = .seconds(10)) async -> Bool {
                await machine.take(step, of: view, before: gate.deadline(at: .now + time))
            }
        }

        let screens = Mutex<[Screen]>([])

        func open(
            _ view: UUID, source: any ViewSource, sound: (any MachineSoundFeed)?, channel: any ViewChannel,
            machine: any ScreenMachine
        ) async throws -> any MachineScreen {
            let screen = Screen(view, machine)
            screens.withLock { $0.append(screen) }
            return screen
        }
    }

    private let engine = FakeEngine()
    private let host = Host()

    private func running() async throws -> (VirtualMachineRunner, FakeMachine, Task<Void, Never>, FakeWorkerCoordinator)
    {
        var spec = Fixtures.spec()
        spec.display = DisplaySpec(width: 1280, height: 800)
        let coordinator = FakeWorkerCoordinator(assignment: MachineAssignment(spec: spec))
        let pair: @Sendable () throws -> (local: any ViewChannel, remote: FileHandle) = {
            (FakeViewChannel(), FileHandle.nullDevice)
        }
        let runner = VirtualMachineRunner(
            id: spec.id, worker: 77, coordinator: coordinator, engine: engine, hostNetwork: FakeHostNetwork(),
            retryDelays: [.milliseconds(1)], guestAgents: .success(FakeGuestAgent.packages), viewChannels: pair,
            screenHost: host, screenChannels: pair)
        let run = Task { [spec] in await runner.run(MachineAssignment(spec: spec)) }
        try await eventually { coordinator.reportedStates == [.running] }
        return (runner, try #require(engine.machines.last), run, coordinator)
    }

    private func open(_ runner: VirtualMachineRunner, _ view: UUID = UUID()) async throws -> Host.Screen {
        _ = try await runner.openView(view, viewer: "iPhone", as: .screen)
        return try #require(host.screens.withLock { $0.last })
    }

    private func finish(_ machine: FakeMachine, _ run: Task<Void, Never>) async {
        machine.finish(with: .stopped)
        await run.value
    }

    private let place = DisplayPoint(x: 100, y: 200)

    @Test func aScreenHasAPlaceAmongTheViewsAndItsEndGivesItBack() async throws {
        let (runner, machine, run, coordinator) = try await running()
        let view = UUID()
        let screen = try await open(runner, view)
        _ = try await runner.openView(UUID(), viewer: "Studio", as: .view)
        for kind in RemoteViewKind.allCases {
            await #expect(throws: ServiceError.remoteViewUnavailable(machine: "alpine", reason: .tooManyViews)) {
                _ = try await runner.openView(UUID(), viewer: "Mini", as: kind)
            }
        }
        await runner.screenEnded(view, .closed)
        #expect(!screen.gate.isOpen)
        #expect(await runner.viewCount == 1)
        try await eventually { coordinator.endedViews.withLock { $0.first?.0 } == view }
        await finish(machine, run)
    }

    // Whoever has the machine's window sees who watches once the device has its socket, not while a ticket waits.
    @Test func aDeviceIsNamedOnceItsSocketIsUp() async throws {
        let (runner, machine, run, _) = try await running()
        var reports = await runner.reports().makeAsyncIterator()
        #expect(await reports.next()?.viewers == [])
        let view = UUID()
        _ = try await open(runner, view)
        await runner.screenOpened(view)
        var shown: [String] = []
        while shown != ["iPhone"], let report = await reports.next() { shown = report.viewers }
        #expect(shown == ["iPhone"])
        await finish(machine, run)
    }

    @Test func inputGoesToTheMachineAndStopsAtTheGate() async throws {
        let (runner, machine, run, _) = try await running()
        let screen = try await open(runner)
        let state = await runner.screenState()
        #expect(state.displays.map { [$0.width, $0.height] } == [[1280, 800]] && state.takesInput)
        #expect(state.takesRelativePointer)
        let frame = state.displays[0].frame
        #expect(await screen.take(.action(.buttonDown(.left, at: place), on: frame)))
        #expect(await screen.take(.action(.buttonUp(.left, at: place), on: nil)))
        #expect(await screen.take(.mouse(MouseReport(deltaX: 5, deltaY: 6))))
        #expect(machine.viewInput == [.buttonDown(.left, at: place), .buttonUp(.left, at: place)])
        #expect(machine.viewFrames == [frame, nil])
        #expect(machine.performedWindowPointers == [.mouse(MouseReport(deltaX: 5, deltaY: 6))])

        #expect(await screen.take(.action(.keyDown(.a), on: nil), within: .seconds(-1)) == false, "its time is over")
        screen.gate.close()
        #expect(await screen.take(.action(.keyDown(.a), on: nil)), "the view ends by itself")
        #expect(await screen.take(.mouse(MouseReport(deltaX: 1))))
        #expect(machine.viewInput.count == 2 && machine.performedWindowPointers.count == 1)
        await finish(machine, run)
    }

    // A tap on a phone doesn't end an agent's work: the viewer sees the machine takes no input, and takes control first.
    @Test func whileAnAgentDrivesOnlyWhatLetsGoPasses() async throws {
        let (runner, machine, run, coordinator) = try await running()
        let screen = try await open(runner)
        #expect(await screen.take(.action(.keyDown(.shift), on: nil)))
        try await runner.showControl(ControlState(VirtualMachineRunnerTests.lease))
        try await eventually { screen.state.withLock { $0.changes } > 0 }
        #expect(await runner.screenState().takesInput == false)

        #expect(await screen.take(.action(.keyDown(.a), on: nil)))
        #expect(await screen.take(.action(.type("rm"), on: nil)))
        #expect(await screen.take(.mouse(MouseReport(deltaX: 5, buttons: [.left]))))
        #expect(machine.viewInput == [.keyDown(.shift)] && machine.performedWindowPointers.isEmpty)
        #expect(await screen.take(.action(.keyUp(.shift), on: nil)))
        #expect(machine.viewInput == [.keyDown(.shift), .keyUp(.shift)])
        #expect(await screen.take(.action(.keyUp(.b), on: nil)), "nothing this viewer holds")
        #expect(machine.viewInput.count == 2 && !coordinator.events.contains(.personTookControl))

        await runner.personTookControl()
        #expect(await runner.screenState().takesInput)
        #expect(await screen.take(.action(.keyDown(.a), on: nil)))
        #expect(machine.viewInput.last == .keyDown(.a))
        await finish(machine, run)
    }

    @Test func aScreensEndLetsGoOfWhatItHeld() async throws {
        let (runner, machine, run, _) = try await running()
        let view = UUID()
        let screen = try await open(runner, view)
        #expect(await screen.take(.action(.keyDown(.shift), on: nil)))
        #expect(await screen.take(.action(.buttonDown(.right, at: place), on: runner.screenState().displays[0].frame)))
        #expect(await screen.take(.mouse(MouseReport(buttons: [.left]))))
        await runner.screenEnded(view, .closed)
        try await eventually {
            machine.performed.contains(.keyUp(.shift)) && machine.performed.contains(.buttonUp(.right, at: place))
                && machine.performedWindowPointers.last == .mouse(MouseReport())
        }
        #expect(await screen.take(.action(.keyDown(.a), on: nil)))
        #expect(!machine.performed.contains(.keyDown(.a)))
        await finish(machine, run)
    }

    // The guest has one relative mouse, and each caller only its own buttons on it.
    @Test func callersShareTheMousesButtons() async throws {
        let (runner, machine, run, _) = try await running()
        let view = UUID()
        let (first, second) = (try await open(runner), try await open(runner, view))
        func last() -> WindowPointer? { machine.performedWindowPointers.last }

        #expect(await first.take(.mouse(MouseReport(buttons: [.left]))))
        #expect(await second.take(.mouse(MouseReport(deltaX: 5))))
        #expect(last() == .mouse(MouseReport(deltaX: 5, buttons: [.left])), "the first still drags")
        machine.windowInput(.mouse(MouseReport(buttons: [.right])))
        try await eventually { last() == .mouse(MouseReport(buttons: [.left, .right])) }
        #expect(await second.take(.mouse(MouseReport(buttons: [.left, .middle]))))
        #expect(last() == .mouse(MouseReport(buttons: [.left, .right, .middle])))

        await runner.screenEnded(view, .closed)
        try await eventually { last() == .mouse(MouseReport(buttons: [.left, .right])) }
        #expect(await first.take(.mouse(MouseReport())))
        #expect(last() == .mouse(MouseReport(buttons: [.right])))
        machine.windowInput(.mouse(MouseReport()))
        try await eventually { last() == .mouse(MouseReport()) }
        await finish(machine, run)
    }

    @Test func aMachineThatStopsEndsItsScreens() async throws {
        let (runner, machine, run, coordinator) = try await running()
        let view = UUID()
        let screen = try await open(runner, view)
        await finish(machine, run)
        #expect(screen.state.withLock { $0.ends } == [.machineStopped] && !screen.gate.isOpen)
        try await eventually { coordinator.endedViews.withLock { $0.first?.0 } == view }
    }
}
