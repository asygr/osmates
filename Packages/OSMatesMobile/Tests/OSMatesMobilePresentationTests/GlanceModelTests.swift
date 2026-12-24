import Foundation
import OSMatesMobileApplication
import OSMatesMobileDomain
import OSMatesMobileTesting
import Testing

@testable import OSMatesMobilePresentation

@Suite(.timeLimit(.minutes(1))) struct GlanceModelTests {
    let connector = ScriptedConnector()
    let link = FakeLink(machines: [
        MachineSummary(
            id: "m1", name: "Debian", state: .running, agent: AgentHold(name: "Codex", isPaused: false)),
        MachineSummary(id: "t1", name: "Base", state: .off, isTemplate: true),
    ])
    let glances = MemoryGlances()
    let machine = MachineReference(macID: "studio", machineID: "m1")

    func desk(_ macs: [PairedMac] = [.sample()]) -> QuestionDesk {
        QuestionDesk(
            MacLibrary(store: MemoryStore(macs), connector: connector, paths: FakePaths(), clock: ManualClock()))
    }

    func app(watch: FakeWatchLink? = nil, demo: QuestionDesk? = nil) async throws -> AppModel {
        let desk = desk()
        let app = AppModel(
            desk: desk, shells: FakeShells(), service: FakePairing(),
            device: DeviceDescription(name: "iPhone", kind: .iPhone, model: ""), hasPasscode: { true },
            glances: GlanceKeeper(store: glances) {},
            watch: watch.map { WatchPairing(link: $0, library: desk.library) },
            makeDemo: { (demo ?? desk, FakeShells()) })
        connector.answer(link)
        app.start()
        link.send(.caughtUp)
        #expect(try await eventually { app.library.macs.first?.isCurrent == true })
        return app
    }

    // MARK: - Widgets

    @Test func theWidgetsGetMachinesAndQuestionsWithoutTheirWords() async throws {
        link.set(questions: [.sample()])
        let app = try await app()
        #expect(try await eventually { await glances.load().questions.count == 1 })
        let glance = await glances.load()
        #expect(glance.macs.first?.machines == [.init(id: "m1", name: "Debian", state: .running, agent: "Codex")])
        #expect(glance.questions.first?.agent == "Codex" && glance.questions.first?.machineName == "Debian")
        await app.own.stop()
    }

    @Test func nothingNewIsWrittenOnlyOnceAMinute() async throws {
        let app = try await app()
        var now = Date.now
        let store = MemoryGlances()
        let keeper = GlanceKeeper(store: store, clock: { now }, written: {})
        await keeper.show(app.own)
        now += 30
        await keeper.show(app.own)
        #expect(await store.saved.count == 1)
        now += 30
        await keeper.show(app.own)
        #expect(await store.saved.count == 2)
        #expect(await store.load().macs.first?.readAt == now)
        await app.own.stop()
    }

    @Test func aWidgetLeadsToItsMachineAndLeavesTheDemoForIt() async throws {
        let app = try await app(demo: desk([]))
        app.startDemo()
        app.open(GlanceLink.machine(machine))
        #expect(!app.isDemo && app.opened == .machine(machine))
        let navigation = Navigation()
        navigation.open(OpenedPlace.questions)
        #expect(navigation.tab == .questions)
        navigation[pagesOf: .machines] = [.about]
        navigation.open(OpenedPlace.machine(machine))
        #expect(navigation.tab == .machines && navigation.machine == machine)
        #expect(navigation[pagesOf: .machines].isEmpty)
        await app.own.stop()
    }

    // MARK: - Apple Watch

    @Test func theWatchIsAddedOnceItSaidItsKeys() async throws {
        let watch = FakeWatchLink(.notOpened)
        let app = try await app(watch: watch)
        let model = try #require(app.watch)
        #expect(try await eventually { model.state.link == .notOpened })
        await model.set(true, on: "studio", reason: "")
        #expect(model.failures["studio"] == .unreachable)
        watch.change(to: .ready(.sample()))
        #expect(try await eventually { model.state.link == .ready(.sample()) })
        await model.set(true, on: "studio", reason: "")
        #expect(try await eventually { model.state.macIDs == ["studio"] })
        #expect(model.failures.isEmpty && watch.lastSent?.macs.count == 1)
        await app.own.stop()
    }

    @Test func theWatchTakesTheMacsMeantForItsKeys() async throws {
        let phone = FakeWatchLink()
        let model = WatchAppModel(
            desk: desk([]), phone: phone, glances: GlanceKeeper(store: glances) {},
            introduce: { () throws(KeyFailure) in .sample() }, makeDemo: { desk([]) })
        connector.answer(link)
        model.start()
        #expect(try await eventually { phone.introduced == [.sample()] })
        phone.arrive(WatchMacs(watchID: "old", macs: [.sample("old")]))
        phone.arrive(WatchMacs(watchID: "watch", macs: [.sample()]))
        #expect(try await eventually { model.library.macs.map(\.id) == ["studio"] })
        link.send(.caughtUp)
        #expect(try await eventually { await glances.load().macs.first?.machines.count == 1 })
        await model.own.stop()
    }

    @Test func aWatchThatIsLockedMakesNoKeys() async throws {
        let phone = FakeWatchLink()
        let model = WatchAppModel(
            desk: desk([]), phone: phone, glances: nil,
            introduce: { () throws(KeyFailure) in throw .locked }, makeDemo: { desk([]) })
        model.start()
        #expect(try await eventually { model.keyFailure == .locked })
        #expect(phone.introduced.isEmpty)
        await model.own.stop()
    }

    // MARK: - Recordings

    func step(_ id: String, picture: String? = nil, at place: VideoPlace? = nil) -> RecordingStep {
        RecordingStep(
            ActivityStep(id: id, time: .now, actor: .agent, actorName: "Codex", action: .look, title: "Looked"),
            pictureID: picture, place: place)
    }

    @Test func theListSaysWhetherRecordingIsOn() async throws {
        let app = try await app()
        let model = RecordingsModel(machine, in: app.own)
        await model.read()
        #expect(model.page == .shown && model.recordings.isEmpty && !model.isRecording)
        link.set(
            recordings: (1...3).map {
                Recording(id: "\($0)", agent: "Codex", startedAt: .now, stepCount: 1, sizeBytes: 1)
            }, isRecording: true)
        await model.read()
        #expect(model.recordings.count == 2 && model.hasMore && model.isRecording)
        await model.readMore()
        #expect(model.recordings.map(\.id) == ["1", "2", "3"] && !model.hasMore)
        link.refuse(.unreachable)
        await model.read()
        #expect(model.page == .shown)
        await app.own.stop()
    }

    @Test func theVideosAndTheirStepsGoTogether() async throws {
        let app = try await app()
        link.set(
            steps: [
                step("1", picture: "p"), step("2", at: VideoPlace("a", at: 1)), step("3", at: VideoPlace("a", at: 5)),
                step("4", at: VideoPlace("b", at: 2)),
            ],
            media: ["p": Data([1])])
        let recording = Recording(
            id: "r", agent: "Codex", startedAt: .now, endedAt: .now, stepCount: 4, sizeBytes: 1,
            videos: ["a", "b"].map { RecordingVideo(id: $0, startedAt: .now, seconds: 10) })
        let model = RecordingModel(recording, of: machine, in: app.own)
        await model.read()
        #expect(model.steps.count == 2 && model.showsVideo && model.current == nil && !model.canGoBack)
        // Before the video began, so it is a picture.
        #expect(await model.goOn() == nil)
        #expect(model.currentID == "1" && model.picture == .shown(Data([1])) && !model.showsVideo)
        #expect(await model.goOn() == VideoPlace("a", at: 1))
        #expect(await model.goOn() == VideoPlace("a", at: 5))
        #expect(model.steps.count == 4 && model.showsVideo)
        #expect(model.video(after: "a") == "b" && model.video(after: "b") == nil)
        await model.played(to: VideoPlace("b", at: 1))
        #expect(model.currentID == "3")
        await model.played(to: VideoPlace("b", at: 2.5))
        #expect(model.currentID == "4" && !model.canGoOn)
        #expect(await model.goBack() == VideoPlace("a", at: 5))
        await app.own.stop()
    }

    @Test func aRecordingOfPicturesBeginsWithTheFirst() async throws {
        let app = try await app()
        link.set(steps: [step("1"), step("2", picture: "gone")])
        let model = RecordingModel(
            Recording(id: "r", agent: "Codex", startedAt: .now, stepCount: 2, sizeBytes: 1), of: machine, in: app.own)
        await model.read()
        #expect(model.currentID == "2" && !model.showsVideo)
        guard case .failed(let failure) = model.picture else {
            Issue.record("\(model.picture)")
            return
        }
        #expect(failure.isRefusal(MacProblem.noSuchMedia))
        await app.own.stop()
    }
}
