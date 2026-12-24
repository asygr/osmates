import Foundation
import OSMatesMobileApplication
import OSMatesMobileClient
import OSMatesMobileDemo
import OSMatesMobileDomain
import OSMatesMobileTesting
import Testing

@testable import OSMatesMobilePresentation

@Suite(.timeLimit(.minutes(1))) struct ModelTests {
    let service = FakePairing()
    let connector = ScriptedConnector()
    let store = MemoryStore()

    func app() -> AppModel {
        AppModel(
            desk: QuestionDesk(
                MacLibrary(store: store, connector: connector, paths: FakePaths(), clock: ManualClock())),
            shells: FakeShells(), service: service,
            device: DeviceDescription(name: "iPhone", kind: .iPhone, model: ""),
            hasPasscode: { true },
            makeDemo: {
                let demo = try DemoMac(
                    name: "Demo Mac", agent: UserAgent(appVersion: "1", model: "iPhone18,1", system: "iOS 27.1"),
                    confirm: { _ in })
                let library = MacLibrary(store: DemoStore([demo.paired]), connector: demo, paths: NoPaths())
                return (QuestionDesk(library), demo.shells)
            })
    }

    @Test func theDemoShowsMachinesAndLeaves() async throws {
        let app = app()
        app.start()
        #expect(try await eventually { app.library.phase == .empty })
        app.startDemo()
        #expect(app.isDemo)
        #expect(try await eventually { app.library.sections(matching: "").first?.machines?.count == 5 })
        app.leaveDemo()

        #expect(!app.isDemo && app.library.phase == .empty)
        await app.own.stop()
    }

    @Test func aNotificationLeavesTheDemoAndLeadsToTheQuestions() async {
        let app = app()
        app.startDemo()
        await app.open(notification: nil)
        #expect(!app.isDemo && app.opened == .questions)
        await app.own.stop()
    }

    @Test func searchKeepsMacsWithAMatch() async throws {
        let app = app()
        app.startDemo()
        #expect(try await eventually { app.library.sections(matching: "").first?.machines?.count == 5 })

        #expect(app.library.sections(matching: "UBUNTU").first?.machines?.map(\.name) == ["ubuntu-dev"])
        #expect(app.library.sections(matching: "nothing").isEmpty)
        app.leaveDemo()
    }

    @Test func aMachinesPageReadsDetailsAndPicture() async throws {
        let app = app()
        app.startDemo()
        let library = app.library
        #expect(try await eventually { library.sections(matching: "").first?.machines?.count == 5 })
        let mac = try #require(library.macs.first)
        let reference = MachineReference(macID: mac.id, machineID: "ubuntu")
        let model = MachineModel(reference, in: library)
        await model.read()
        await library.pictures.load(reference)

        #expect(model.details?.sharedFolders.map(\.name) == ["Projects", "Fixtures"])
        #expect(model.usage?.usedBytes == 21 << 30)
        #expect(library.pictures.png(of: reference) != nil)
        #expect(library.mark(of: reference) != nil)
        app.leaveDemo()
    }

    @Test func aCodePairs() async throws {
        let app = app()
        app.start()
        #expect(try await eventually { app.library.phase == .empty })
        let model = app.addMac()
        model.entries = [.code]
        model.scanned("https://example.com")
        #expect(model.scanFailure == .notAPairingCode && model.step == .start)
        model.scanned("code")
        #expect(model.step == .asking(macName: "Mac Studio"))
        let comparison = AddMacModel.Comparison(digits: "642338", macName: "Mac Studio", asksHere: false)
        #expect(try await eventually { model.step == .comparing(comparison) })
        service.allow()

        #expect(try await eventually { model.step == .added(.sample()) })
        #expect(await store.macs.count == 1)
        await app.own.stop()
    }

    @Test func aTypedAddressAsksOnBothSides() async throws {
        let app = app()
        app.start()
        #expect(try await eventually { app.library.phase == .empty })
        let model = app.addMac()
        #expect(!model.canConnect)
        model.address = "mac-studio.local"
        model.connect()
        #expect(
            try await eventually {
                model.step == .comparing(.init(digits: "642338", macName: nil, asksHere: true))
            })
        model.sameDigits()
        #expect(model.step == .comparing(.init(digits: "642338", macName: nil, asksHere: false)))
        service.allow()

        #expect(try await eventually { model.step == .added(.sample()) })
        await app.own.stop()
    }

    @Test func otherDigitsEndIt() async throws {
        let app = app()
        app.start()
        let model = app.addMac()
        model.entries = [.address]
        model.address = "mac-studio.local"
        model.connect()
        #expect(try await eventually { if case .comparing = model.step { true } else { false } })
        model.otherDigits()
        #expect(model.step == .failed(.otherDigits, macName: nil))
        #expect(try await eventually { service.isCancelled })

        model.tryAgain()
        #expect(model.step == .start && model.entries == [.address])
        await app.own.stop()
    }

    @Test func comingBackTriesAgainOnlyAfterTheLocalNetworkQuestion() async throws {
        let app = app()
        app.start()
        service.fail(.mac(.localNetworkDenied))
        let model = app.addMac()
        model.address = "mac-studio.local"
        model.connect()
        #expect(try await eventually { model.step == .failed(.mac(.localNetworkDenied), macName: nil) })
        service.fail(.closed)
        model.cameBack()
        #expect(try await eventually { model.step == .failed(.closed, macName: nil) })
        model.cameBack()
        #expect(model.step == .failed(.closed, macName: nil))
        await app.own.stop()
    }

    // What a code holds is for one window and one Mac. An address stays right.
    @Test(arguments: [PairingFailure.closed, .mac(.otherComputer)])
    func anotherTryScansANewCodeOrAsksAtTheSameAddress(_ failure: PairingFailure) async throws {
        let app = app()
        app.start()
        #expect(try await eventually { app.library.phase == .empty })
        service.fail(failure)
        let model = app.addMac()
        model.entries = [.code]
        model.scanned("code")
        #expect(try await eventually { model.step == .failed(failure, macName: "Mac Studio") })
        #expect(model.needsNewCode && !model.canRepeat)
        model.tryAgain()
        #expect(model.step == .start && model.entries == [.code])

        model.startOver(at: [.address])
        model.address = "mac-studio.local"
        model.connect()
        #expect(try await eventually { model.step == .failed(failure, macName: nil) })
        #expect(!model.needsNewCode && model.canRepeat)
        service.fail(nil)
        model.tryAgain()
        #expect(try await eventually { if case .comparing = model.step { true } else { false } })
        model.cancel()
        await app.own.stop()
    }

    @Test func theSameCodeGoesOnAfterAPassingFailure() async throws {
        let app = app()
        app.start()
        #expect(try await eventually { app.library.phase == .empty })
        service.fail(.mac(.unreachable))
        let model = app.addMac()
        model.entries = [.code]
        model.scanned("code")
        #expect(try await eventually { model.step == .failed(.mac(.unreachable), macName: "Mac Studio") })
        #expect(model.canRepeat && !model.needsNewCode)
        service.fail(nil)
        model.tryAgain()
        #expect(try await eventually { if case .comparing = model.step { true } else { false } })
        model.cancel()
        await app.own.stop()
    }

    @Test func aTextThatIsNoAddressIsSaidSo() {
        let model = app().addMac()
        model.address = "https://mac.local/a"
        model.connect()

        #expect(model.step == .failed(.notAnAddress, macName: nil))
    }
}

@Suite(.timeLimit(.minutes(1))) struct MachineModelTests {
    let connector = ScriptedConnector()
    let link = FakeLink(
        machines: [.init(id: "m1", name: "Debian", state: .running)],
        picture: MachinePicture(png: Data([1]), tag: "1"))
    let reference = MachineReference(macID: "studio", machineID: "m1")

    func library() -> LibraryModel {
        let library = LibraryModel(
            desk: QuestionDesk(
                MacLibrary(
                    store: MemoryStore([.sample()]), connector: connector, paths: FakePaths(), clock: ManualClock())),
            shells: FakeShells())
        library.start()
        return library
    }

    func read(_ library: LibraryModel) async throws {
        connector.answer(link)
        link.send(.caughtUp, id: "r1-0")
        #expect(try await eventually { library.mac("studio")?.isCurrent == true })
    }

    @Test func aPageOpenedWhileTheMacIsAwaySaysWhy() async throws {
        let library = library()
        let model = MachineModel(reference, in: library)
        #expect(model.page == .loading)
        connector.answer(.unreachable)

        #expect(try await eventually { model.page == .unreachable(.unreachable) })
        await library.stop()
    }

    @Test func aMachineThatIsDeletedIsGoneAndCanComeBack() async throws {
        let library = library()
        try await read(library)
        let model = MachineModel(reference, in: library)
        await model.read()
        #expect(model.summary?.name == "Debian" && model.details != nil)
        // The Mac's answer about the machine is here before its new list.
        link.set(machines: [])
        await model.read()
        #expect(model.page == .gone)
        link.send(.machine("m1"), id: "r1-1")
        #expect(try await eventually { library.mac("studio")?.machines == [] })
        #expect(model.page == .gone)

        link.set(machines: [.init(id: "m1", name: "Debian", state: .off)])
        link.send(.machine("m1"), id: "r1-2")
        #expect(try await eventually { library.mac("studio")?.machines?.count == 1 })
        await model.read()
        #expect(model.summary?.state == .off)
        await library.stop()
    }

    @Test func aFailedReadLeavesThePage() async throws {
        let library = library()
        try await read(library)
        let model = MachineModel(reference, in: library)
        await model.read()
        link.refuse(.unreachable)
        await model.read()

        #expect(model.summary?.name == "Debian")
        await library.stop()
    }

    @Test func aMachineOfARemovedMacIsGoneWithItsPicture() async throws {
        let library = library()
        try await read(library)
        // Added once the first is connected: the connector's answer goes to whoever asks first.
        try await library.library.add(.sample("mini"))
        #expect(try await eventually { library.macIDs == ["studio", "mini"] })
        let model = MachineModel(reference, in: library)
        await model.read()
        await library.pictures.load(reference)
        #expect(library.pictures.png(of: reference) != nil)
        _ = try await library.remove("studio")

        #expect(try await eventually { library.macIDs == ["mini"] })
        #expect(model.page == .gone && library.pictures.png(of: reference) == nil)
        await library.stop()
    }
}

@Suite struct MacNoticeTests {
    @Test func aMacLastSeenOverAVPNSaysSo() {
        var mac = PairedMac.sample()
        #expect(MacNotice(.unreachable, mac: mac) == .unreachable)
        mac.lastAddress = MacAddress(host: "100.64.0.1", kind: .vpn)
        #expect(MacNotice(.unreachable, mac: mac) == .vpnNeeded)
    }

    @Test func oldMachinesStayWithTheirTime() {
        var snapshot = MacSnapshot(mac: .sample(), state: .failed(.unreachable))
        #expect(MacSection(snapshot).staleSince == nil && MacSection(snapshot).machines == nil)
        snapshot.machines = [.init(id: "m1", name: "Debian", state: .running)]
        snapshot.readAt = .distantPast
        #expect(MacSection(snapshot).staleSince == .distantPast)
        snapshot.state = .connected(MacAddress(host: "a"))
        snapshot.isCurrent = true
        #expect(MacSection(snapshot).staleSince == nil && !MacSection(snapshot).isStale)
    }

    @Test(arguments: [ConnectionState.paused, .connecting(after: nil), .connected(MacAddress(host: "a"))])
    func whatWasReadBeforeIsOldUntilItIsReadAgain(_ state: ConnectionState) {
        var snapshot = MacSnapshot(mac: .sample(), state: state)
        #expect(MacSection(snapshot).staleSince == nil)
        snapshot.machines = [.init(id: "m1", name: "Debian", state: .running)]
        snapshot.readAt = .distantPast

        let section = MacSection(snapshot)
        #expect(section.notice == nil && section.isStale && section.staleSince == .distantPast)
    }

    @Test func onlyAPersonHelpsWithAPairingThatIsGone() {
        let mac = PairedMac.sample()
        #expect(MacNotice(.removed, mac: mac).action == .addAgain)
        #expect(MacNotice(.localNetworkDenied, mac: mac).action == .openSettings)
        #expect(MacNotice(.keys(.lost), mac: mac).action == .manageMacs)
        #expect(MacNotice(.noNetwork, mac: mac).action == .tryAgain)
    }
}
