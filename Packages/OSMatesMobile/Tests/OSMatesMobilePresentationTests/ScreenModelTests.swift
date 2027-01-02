import Foundation
import OSMatesFakeMac
import OSMatesMobileApplication
import OSMatesMobileDomain
import OSMatesMobileTesting
import OSMatesScreenViewer
import OSMatesScreenWire
import Testing

@testable import OSMatesMobilePresentation

final class BlankRenderer: ScreenRendering {
    func configure(_ configuration: VideoConfiguration) {}
    func show(_ frame: VideoFrame) -> Bool { true }
    func clear() {}
}

struct SilentSpeaker: SoundPlaying {
    func play(_ packet: Data) {}
    func stop() {}
}

@Suite(.timeLimit(.minutes(1))) struct ScreenModelTests {
    let connector = ScriptedConnector()
    let mac = PairedMac.sample()
    let reference = MachineReference(macID: "studio", machineID: "ubuntu")

    static func machine(_ agent: AgentHold? = AgentHold(name: "Claude Code", isPaused: false)) -> MachineSummary {
        MachineSummary(id: "ubuntu", name: "ubuntu-dev", state: .running, system: .linux, agent: agent)
    }

    func open(_ link: FakeLink, clock: ManualClock = ManualClock()) async throws -> (LibraryModel, ScreenModel) {
        let library = LibraryModel(
            desk: QuestionDesk(
                MacLibrary(store: MemoryStore([mac]), connector: connector, paths: FakePaths(), clock: clock)),
            shells: FakeShells())
        library.start()
        connector.answer(link)
        link.send(.caughtUp)
        #expect(try await eventually { library.mac("studio")?.machines != nil })
        let model = ScreenModel(reference, in: library, renderer: BlankRenderer(), sound: SilentSpeaker())
        model.viewer.setSize(.init(width: 1170, height: 731), framesPerSecond: 60)
        model.viewer.start()
        return (library, model)
    }

    func show(_ link: FakeLink, _ model: ScreenModel) async throws -> FakeScreen {
        #expect(try await eventually { link.screens.last?.isClosed == false })
        let screen = try #require(link.screens.last)
        screen.send(
            .frame(
                VideoFrame(display: 0, configuration: 1, isKey: true, sequence: 1, microseconds: 0, data: Data([1]))))
        #expect(try await eventually { model.cover == nil })
        return screen
    }

    @Test func itIsViewOnlyUntilControlIsTaken() async throws {
        let link = FakeLink(machines: [Self.machine()])
        let (library, model) = try await open(link)
        #expect(model.cover == .connecting && !model.canTakeControl)
        let screen = try await show(link, model)
        #expect(model.canTakeControl && !model.isInControl && !model.canReturnControl)
        model.tap(KeyUsage.escape)
        await model.paste("rm -rf")
        #expect(screen.inputs.isEmpty && link.clipboard == "")

        await model.takeControl()
        #expect(try await eventually { model.isInControl && model.canReturnControl })
        model.tap(KeyUsage.escape)
        #expect(screen.inputs.count == 2)
        #expect(model.notice == nil)
        await library.stop()
    }

    @Test func nothingFollowsAReturnOfControl() async throws {
        let link = FakeLink(machines: [Self.machine(AgentHold(name: "Claude Code", isPaused: true))])
        let (library, model) = try await open(link)
        let screen = try await show(link, model)
        #expect(try await eventually { model.isInControl })
        // Until it waits for the Mac.
        let returned = Task.immediate { await model.returnControl() }
        model.tap(KeyUsage.return)
        await returned.value
        model.tap(KeyUsage.return)
        #expect(screen.inputs.isEmpty)
        #expect(try await eventually { model.canTakeControl })
        model.controlChanged(to: false)
        #expect(!model.isInControl)
        await library.stop()
    }

    @Test func aRefusedReturnKeepsControl() async throws {
        let link = FakeLink(machines: [Self.machine(AgentHold(name: "Claude Code", isPaused: true))])
        let (library, model) = try await open(link)
        let screen = try await show(link, model)
        #expect(try await eventually { model.isInControl })
        let failure = MacFailure.refused(MacProblem(code: "busy", title: "Try again in a moment."))
        link.refuseControl(failure)
        await model.returnControl()
        #expect(model.notice == .failed(failure) && model.isInControl)
        model.tap(KeyUsage.escape)
        #expect(screen.inputs.count == 2)
        await library.stop()
    }

    @Test func aSecondReturnChangesNothingOfTheFirst() async throws {
        let link = FakeLink(machines: [Self.machine(AgentHold(name: "Claude Code", isPaused: true))])
        let (library, model) = try await open(link)
        let screen = try await show(link, model)
        #expect(try await eventually { model.isInControl })
        let (hold, letGo) = AsyncStream.makeStream(of: Void.self)
        link.holdControl(until: hold)
        let first = Task { await model.returnControl() }
        #expect(try await eventually { model.isChangingControl })
        await model.returnControl()
        #expect(model.isChangingControl && !model.isInControl)
        model.tap(KeyUsage.return)
        #expect(screen.inputs.isEmpty)
        letGo.finish()
        await first.value
        #expect(try await eventually { model.canTakeControl })
        #expect(screen.inputs.isEmpty && !model.isInControl)
        await library.stop()
    }

    @Test func aStallKeepsControlAndTakesNoKeys() async throws {
        let link = FakeLink(machines: [Self.machine(AgentHold(name: "Claude Code", isPaused: true))])
        let (library, model) = try await open(link)
        let screen = try await show(link, model)
        #expect(try await eventually { model.takesInput })
        model.toggle(KeyUsage.control)
        screen.set(stuck: true)
        #expect(try await eventually { model.cover == .stalled })
        #expect(model.isInControl && !model.takesInput)
        model.tap(KeyUsage.escape)
        #expect(model.modifiers == [KeyUsage.control])
        // What nobody typed into is empty again, so that a later Delete isn't one letter off.
        #expect(model.fieldChanged(to: "c"))
        #expect(model.notice == .inputLost)
        screen.set(stuck: false)
        #expect(try await eventually { model.takesInput })
        #expect(screen.inputs.isEmpty)
        model.tap(KeyUsage.escape)
        #expect(screen.inputs.count == 4 && model.modifiers.isEmpty)
        await library.stop()
    }

    @Test func controlTakenElsewhereIsSaid() async throws {
        let link = FakeLink(machines: [Self.machine(AgentHold(name: "Claude Code", isPaused: true))])
        let (library, model) = try await open(link)
        let screen = try await show(link, model)
        #expect(try await eventually { model.isInControl })
        model.toggle(KeyUsage.control)
        screen.set(takesInput: false)
        #expect(try await eventually { !model.isInControl })
        model.controlChanged(to: false)
        #expect(model.notice == .controlEnded(agent: "Claude Code") && model.modifiers.isEmpty)
        await library.stop()
    }

    @Test func modifiersGoWithTheNextKeyAlone() async throws {
        let link = FakeLink(machines: [Self.machine(nil)])
        let (library, model) = try await open(link)
        let screen = try await show(link, model)
        #expect(try await eventually { model.isInControl })
        model.toggle(KeyUsage.control)
        #expect(model.fieldChanged(to: "c"))
        model.fieldWasEmptied()
        #expect(
            screen.inputs == [
                .key(usage: KeyUsage.control, isDown: true), .key(usage: 0x06, isDown: true),
                .key(usage: 0x06, isDown: false), .key(usage: KeyUsage.control, isDown: false),
            ])
        #expect(!model.fieldChanged(to: "c"))
        #expect(screen.inputs.last == .text("c"))
        #expect(model.fieldChanged(to: "c\n"))
        #expect(screen.inputs.last == .key(usage: KeyUsage.return, isDown: false))
        await library.stop()
    }

    @Test func pasteAndCopyUseTheMachinesClipboard() async throws {
        var windows = Self.machine(nil)
        windows.system = .windows
        let link = FakeLink(machines: [windows])
        let (library, model) = try await open(link)
        let screen = try await show(link, model)
        #expect(try await eventually { model.isInControl })
        await model.paste("chào")
        #expect(link.clipboard == "chào")
        #expect(screen.inputs.first == .key(usage: KeyUsage.control, isDown: true) && screen.inputs.count == 4)
        #expect(await model.copy() == "chào")
        #expect(model.notice == .copied)
        await library.stop()
    }

    @Test func theCoverSaysWhatKeepsTheScreenAway() async throws {
        let link = FakeLink(machines: [Self.machine()])
        let (library, model) = try await open(link)
        let screen = try await show(link, model)
        screen.set(noPicture: NoPicture.locked.rawValue)
        #expect(try await eventually { model.cover == .noPicture(.locked) })
        screen.set(noPicture: 200)
        #expect(try await eventually { model.cover == .noPicture(nil) })
        screen.end(.machineStopped)
        #expect(try await eventually { model.cover == .machineOff(model.summary) })
        // It runs again.
        model.didWake()
        #expect(try await eventually { link.screens.count == 2 && model.viewer.phase == .live })
        link.screens.last?.end(.tooManyViewers)
        #expect(try await eventually { model.cover == .tooManyViewers })
        #expect(model.cover?.canRetry == true)
        await library.stop()
    }

    @Test func aMachineThatStopsAndRunsAgainWakesTheScreen() async throws {
        let link = FakeLink(machines: [Self.machine()])
        let (library, model) = try await open(link)
        let screen = try await show(link, model)
        #expect(model.isWatching)
        var machine = Self.machine()
        machine.state = .stopping
        link.set(machines: [machine])
        link.send(.machine("ubuntu"))
        let running = model.wake
        #expect(try await eventually { model.summary?.state == .stopping })
        // The page tries again on each change of this.
        let stopping = model.wake
        #expect(stopping != running)
        screen.end(.machineStopped)
        #expect(try await eventually { model.cover == .machineOff(machine) })
        #expect(model.cover?.canRetry == false && !model.isWatching)
        model.didWake()
        #expect(model.viewer.phase == .ended(.machineStopped))
        // The guest cancelled its shutdown.
        link.set(machines: [Self.machine()])
        link.send(.machine("ubuntu"))
        #expect(try await eventually { model.wake != stopping })
        #expect(model.cover?.canRetry == true)
        model.didWake()
        #expect(try await eventually { link.screens.count == 2 && model.viewer.phase == .live })
        await library.stop()
    }

    @Test func aMacThatGoesAwayBringsTheScreenBackWhenItReturns() async throws {
        let (first, next) = (FakeLink(machines: [Self.machine()]), FakeLink(machines: [Self.machine()]))
        let clock = ManualClock()
        let (library, model) = try await open(first, clock: clock)
        _ = try await show(first, model)
        connector.answer(.unreachable)
        first.end()
        #expect(try await eventually { model.cover == .reconnecting || model.cover == .mac(.unreachable) })
        clock.advance(by: .seconds(2))
        #expect(try await eventually { model.cover == .mac(.unreachable) })
        connector.answer(next)
        clock.advance(by: .seconds(60))
        #expect(try await eventually { model.wake.isConnected })
        model.didWake()
        #expect(try await eventually { next.screens.count == 1 && model.viewer.phase == .live })
        #expect(first.screens.allSatisfy { $0.isClosed })
        await library.stop()
    }

    @Test func aMachineThatIsGoneIsSaid() async throws {
        let link = FakeLink(machines: [Self.machine()])
        let (library, model) = try await open(link)
        _ = try await show(link, model)
        link.set(machines: [])
        link.send(.machine("ubuntu"))
        #expect(try await eventually { model.cover == .machineGone })
        #expect(!model.canTakeControl && !model.canCopy)
        await library.stop()
    }
}
