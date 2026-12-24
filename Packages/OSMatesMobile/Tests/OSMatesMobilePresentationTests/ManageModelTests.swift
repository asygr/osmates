import Foundation
import OSMatesMobileApplication
import OSMatesMobileDomain
import OSMatesMobileTesting
import Testing

@testable import OSMatesMobilePresentation

@Suite(.timeLimit(.minutes(1))) struct ManageModelTests {
    let connector = ScriptedConnector()
    let link: FakeLink
    let clock = ManualClock()
    let reference = MachineReference(macID: "studio", machineID: "m1")
    let machine = MachineSummary(
        id: "m1", name: "Debian", state: .running,
        actions: [
            MachineAction(.suspend), MachineAction(.delete, needsConfirmation: true),
            MachineAction(.undoSession, needsConfirmation: true),
        ])

    init() { link = FakeLink(machines: [machine]) }

    func app(hasPasscode: Bool = true) async throws -> AppModel {
        let library = MacLibrary(
            store: MemoryStore([.sample()]), connector: connector, paths: FakePaths(), clock: clock)
        let app = AppModel(
            desk: QuestionDesk(library), shells: FakeShells(), service: FakePairing(),
            device: DeviceDescription(name: "iPhone", kind: .iPhone, model: ""), hasPasscode: { hasPasscode },
            makeDemo: { (QuestionDesk(library), FakeShells()) })
        connector.answer(link)
        app.start()
        link.send(.caughtUp)
        #expect(try await eventually { app.library.macs.first?.isCurrent == true })
        return app
    }

    func action(_ kind: MachineAction.Kind) throws -> MachineAction { try #require(machine.action(kind)) }

    // MARK: - Actions

    @Test func whatNeedsNoConfirmationIsDoneAtOnce() async throws {
        let actions = ActionModel(app: try await app()) { _ in "why" }
        await actions.begin(try action(.suspend), of: machine, on: "studio")
        #expect(link.orders.map(\.order) == [.machine("m1", .suspend)])
        #expect(actions.question == nil)
    }

    @Test func whatNeedsOneIsAskedAboutWithWhatIsLost() async throws {
        let actions = ActionModel(app: try await app()) { "Delete \($0.name)" }
        await actions.begin(try action(.delete), of: machine, on: "studio")
        let question = try #require(actions.question)
        #expect(link.orders.isEmpty && question.topic == .delete(snapshotCount: 0))

        await actions.perform(question.request)
        #expect(link.orders.map(\.order) == [.machine("m1", .delete(snapshotCount: 0))])
        #expect(link.orders.first?.reason == "Delete Debian")
    }

    @Test func anActionThatTheMacCallsOrdinaryIsNotAskedAbout() async throws {
        let actions = ActionModel(app: try await app()) { _ in "" }
        await actions.begin(MachineAction(.undoSession), of: machine, on: "studio")
        #expect(link.orders.map(\.order) == [.machine("m1", .undoSession(snapshotID: "s1"))])
    }

    @Test func aRefusalIsShownInTheMacsWordsAndACancelIsNot() async throws {
        let actions = ActionModel(app: try await app()) { _ in "" }
        let refusal = MacFailure.refused(MacProblem(code: "machineBusy", title: "It is busy."))
        link.answer(.failure(.keys(.cancelled)), .failure(refusal))
        await actions.begin(try action(.suspend), of: machine, on: "studio")
        #expect(actions.refusal == nil && actions.help == nil)
        await actions.begin(try action(.suspend), of: machine, on: "studio")
        #expect(actions.refusal?.failure == refusal)
    }

    @Test(arguments: [(true, ActionModel.ConfirmingHelp.allowAgain(macID: "studio")), (false, .noPasscode)])
    func aDeviceThatCannotConfirmIsHelped(hasPasscode: Bool, help: ActionModel.ConfirmingHelp) async throws {
        let actions = ActionModel(app: try await app(hasPasscode: hasPasscode)) { _ in "" }
        link.answer(.failure(.cannotConfirm))
        await actions.perform(.init(.machine("m1", .forceStop), on: "studio", name: "Debian"))
        #expect(actions.help == help && actions.refusal == nil)
    }

    @Test func aNewTPMIsAgreedToFirst() async throws {
        let actions = ActionModel(app: try await app()) { _ in "" }
        link.answer(.failure(.refused(MacProblem(code: MacProblem.newTPMNeeded, title: "A new TPM."))))
        let order = MachineOrder.clone(CloneOrder(name: "copy"))
        await actions.perform(.init(.machine("m1", order), on: "studio", name: "Debian"))
        let question = try #require(actions.question)
        #expect(question.topic == .newTPM)
        await actions.perform(question.request)
        #expect(link.orders.last?.order == .machine("m1", .clone(CloneOrder(name: "copy", replacesTPM: true))))
        #expect(link.orders.first?.key != link.orders.last?.key)
    }

    @Test func aSheetSendsTheSameOrderWithItsKeyAfterNoAnswer() async throws {
        let sheet = ActionModel(app: try await app(), isForOneOrder: true) { _ in "" }
        func request(_ name: String = "a") -> ActionModel.Request {
            .init(.create(NewMachine(systemID: "debian", name: name)), on: "studio", name: name)
        }
        let first = request()
        link.answer(.failure(.unreachable))
        let sent = Task { await sheet.perform(first) }
        #expect(await clock.nextSleep() == .seconds(60))
        #expect(sheet.isSending)
        clock.advance(by: .seconds(60))
        #expect(await sent.value == nil)
        #expect(sheet.refusal?.failure.isWithoutAnswer == true && !sheet.isSending)

        // The person taps Cancel in the alert, then Create, which makes a new request of the same words.
        #expect(await sheet.perform(request()) == .done)
        #expect(link.orders.map(\.key) == [first.key, first.key])
        await sheet.perform(request("b"))
        #expect(link.orders.last?.key != first.key)
    }

    @Test(arguments: [true, false])
    func whetherARevertTurnsTheMachineOffComesFromTheMac(turnsOff: Bool) async throws {
        let actions = ActionModel(app: try await app()) { _ in "" }
        let snapshot = MachineSnapshot(id: "s1", title: "Clean", createdAt: .distantPast, contents: .diskAndMemory)
        await actions.revert(
            MachineAction(.revert, needsConfirmation: true), of: machine, on: "studio", to: snapshot,
            in: SnapshotList([snapshot], savesFirst: .diskAndMemory, turnsOff: turnsOff))
        #expect(
            actions.question?.topic
                == .revert(snapshot, savesFirst: .diskAndMemory, problem: nil, turnsOff: turnsOff))
    }

    @Test(arguments: [(Creation.State.running, true), (.stopped, false)])
    func aCreationThatStoppedIsRemovedAndNotStopped(state: Creation.State, isRunning: Bool) async throws {
        let actions = ActionModel(app: try await app()) { _ in "" }
        actions.delete(Creation(id: "c1", name: "build", state: state), on: "studio")
        let question = try #require(actions.question)
        #expect(question.topic == .deleteCreation(isRunning: isRunning))
        #expect(question.request.order == .deleteCreation("c1", wasRunning: isRunning))
    }

    @Test func nothingGoesOnWithAMachineWhoseMacIsAway() async throws {
        link.set(jobs: [MacJob(id: "j1", kind: .snapshot, machineID: "m1")])
        let library = try await app().library
        #expect(library.isCurrent("studio") && library.job(of: reference)?.id == "j1")
        link.end()
        #expect(try await eventually { !library.isCurrent("studio") })
        #expect(library.machine(reference) != nil && library.job(of: reference) == nil)
    }

    // MARK: - Settings

    func settingsModel(_ app: AppModel, _ clock: ManualClock) async -> MachineSettingsModel {
        var settings = MachineSettings(tag: "1", name: Setting("Debian"))
        settings.sound = Setting(true)
        settings.cpuCount = NumberSetting(Setting(4), range: NumberRange(minimum: 1, maximum: 8, usual: 4))
        link.set(settings: settings)
        let model = MachineSettingsModel(reference, in: app.library, clock: clock)
        await model.read()
        return model
    }

    @Test func changesInAQuietMomentAreOne() async throws {
        let clock = ManualClock()
        let model = await settingsModel(try await app(), clock)
        model.change(SettingsChange(cpuCount: 5))
        model.change(SettingsChange(cpuCount: 6))
        model.change(SettingsChange(sound: false))
        #expect(model.settings?.cpuCount?.setting.value == 6 && model.settings?.sound?.value == false)
        #expect(link.changes.isEmpty)
        await model.save()
        #expect(link.changes == [SettingsChange(cpuCount: 6, sound: false)])
        #expect(!model.isSaving && model.settings?.cpuCount?.setting.value == 6)
    }

    @Test func aRefusedChangeGoesBack() async throws {
        let model = await settingsModel(try await app(), ManualClock())
        let refusal = MacFailure.refused(MacProblem(code: MacProblem.settingNeedsMachineOff, title: "Shut it down."))
        link.refuseChanges(refusal)
        model.change(SettingsChange(cpuCount: 8))
        await model.save()
        #expect(model.refusal == refusal)
        #expect(model.settings?.cpuCount?.setting.value == 4)
    }

    @Test func aChangeOverSomebodyElsesIsKept() async throws {
        let model = await settingsModel(try await app(), ManualClock())
        var other = MachineSettings(tag: "9", name: Setting("Trixie"))
        other.sound = Setting(true)
        link.set(settings: other)
        model.change(SettingsChange(sound: false))
        await model.save()
        #expect(model.refusal == nil)
        #expect(model.settings?.name.value == "Trixie" && model.settings?.sound?.value == false)
    }

    @Test func aNetworkChangeWaitsForTheChangeBeforeIt() async throws {
        let model = await settingsModel(try await app(), ManualClock())
        model.change(SettingsChange(sound: false))
        await model.change(NetworkChange(network: "none"), reason: "why")
        #expect(link.changes == [SettingsChange(sound: false)])
        #expect(link.networkChanges == [NetworkChange(network: "none")])
        #expect(model.refusal == nil && !model.isSaving)
    }

    @Test func aNetworkThatIsNotConfirmedGoesBackWithoutAWord() async throws {
        let model = await settingsModel(try await app(), ManualClock())
        link.refuseChanges(.keys(.cancelled))
        await model.change(NetworkChange(network: "none"), reason: "why")
        #expect(model.refusal == nil && !model.isSaving)
    }

    // MARK: - New machine

    @Test func aNewMachineSaysWhatIsMissing() async throws {
        link.set(systems: [
            CatalogSystem(id: "win", title: "Windows", isAvailable: false),
            CatalogSystem(
                id: "debian", title: "Debian", password: .required,
                cpuCount: NumberRange(minimum: 1, maximum: 8, usual: 4)),
            CatalogSystem(id: "t1", title: "Base", templateID: "m9", isTemplate: true),
        ])
        let model = NewMachineModel(on: "studio", in: try await app().library)
        await model.read()
        #expect(model.systemID == "debian" && model.cpuCount == 4)
        // There is a machine called Debian.
        #expect(model.name == "Debian 2")
        #expect(model.lack == .password)
        model.password = "a"
        #expect(model.lack == .repeatedPassword && model.order == nil)
        model.passwordAgain = "a"
        #expect(
            model.order
                == .create(NewMachine(systemID: "debian", name: "Debian 2", cpuCount: 4, password: "a")))
        model.systemID = "t1"
        #expect(model.name == "Base" && model.order == .machine("m9", .clone(CloneOrder(name: "Base"))))
    }

    @Test func aPasswordIsNotPrinted() {
        let machine = NewMachine(systemID: "debian", name: "a", password: "correct horse")
        #expect(!"\(machine)".contains("horse"))
        #expect(!"\(MacOrder.create(machine))".contains("horse"))
        #expect(!String(reflecting: MacOrder.create(machine)).contains("horse"))
    }

    @Test(
        arguments: [
            (NumberRange(minimum: 1, maximum: 4, usual: 2), 3, [1, 2, 3, 4]),
            (NumberRange(minimum: 2, maximum: 48, usual: 8), 12, [2, 4, 8, 12, 16, 32, 48]),
            (NumberRange(minimum: 16, maximum: 1024, step: 16, usual: 64), 64, [16, 32, 64, 128, 256, 512, 1024]),
        ] as [(NumberRange, Int64, [Int64])]
    )
    func aNumberHasFewChoices(range: NumberRange, value: Int64, choices: [Int64]) {
        #expect(range.choices(with: value) == choices)
    }

    // MARK: - Activity

    @Test func activityIsReadPageByPageAndGroupedByAgent() async throws {
        func step(_ id: String, _ actor: ActivityStep.Actor, _ session: String? = nil) -> ActivityStep {
            ActivityStep(
                id: id, time: .distantPast, sessionID: session, actor: actor, actorName: "Claude Code", action: .run,
                title: "Ran a command")
        }
        link.set(activity: [
            step("5", .agent, "s2"), step("4", .agent, "s2"), step("3", .agent, "s1"), step("2", .person),
            step("1", .person),
        ])
        let model = ActivityModel(reference, in: try await app().library)
        await model.read()
        #expect(model.steps.map(\.id) == ["5", "4"] && model.hasMore)
        await model.readMore()
        await model.readMore()
        #expect(model.steps.count == 5 && !model.hasMore)
        #expect(model.groups.map(\.steps.count) == [2, 1, 2])
        #expect(model.groups.map(\.agent) == ["Claude Code", "Claude Code", nil])
        model.actor = .person
        await model.read()
        #expect(model.steps.map(\.id) == ["2", "1"])
    }

    // MARK: - Navigation

    @Test func theMachinesPagesGoWithIt() {
        let navigation = Navigation()
        navigation.machine = reference
        navigation[pagesOf: .machines] = [.snapshots(reference)]
        navigation.machine = MachineReference(macID: "studio", machineID: "m2")
        #expect(navigation[pagesOf: .machines].isEmpty)
    }
}
