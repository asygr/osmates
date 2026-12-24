import Foundation
import OSMatesApplication
import OSMatesDomain
import OSMatesExpectations
import OSMatesTesting
import Testing

@Suite(.timeLimit(.minutes(1))) struct AgentAccessTests {
    let world = AgentWorld()
    static let downloads = PermissionTarget.folder(path: "/Users/me/Downloads", access: .into)

    var access: AgentAccess { world.access }

    func secondSession() async throws -> AgentSession {
        try await world.session(501, clientProcess: 301)
    }

    // MARK: - The machine question

    @Test func theFirstUseOfAMachineAsksOnceForAllOfIt() async throws {
        let session = try await world.session()
        let dev = try await world.facts(world.machine())

        let question = try await world.asked(.observe(dev), by: session)

        #expect(question.subject == .machine(dev.id, name: "dev", shares: []))
        #expect(question.durations == [.always, .session])
        #expect(question.title(in: .english) == "Let “claude-code” by Anthropic PBC use “dev”?")
        #expect(world.presenter.openings == 1, "no app waits for questions, so osmatesd opens it")
        try await access.answer(question.id, with: .allow(.always))
        for operation in [
            AgentOperation.input(dev), .execute(dev), .snapshot(dev), .revert(dev), .start(dev), .stop(dev),
            .writeFiles(dev), .control(dev), .growDisk(dev), .rename(dev),
        ] {
            try await world.call(operation, by: session)
        }
        #expect(world.permissions.book?.grants.map(\.target) == [.machine(dev.id)])
    }

    @Test func aSessionsYesEndsWithItAndIsNeverStored() async throws {
        let session = try await world.session()
        let dev = try await world.facts(world.machine())
        try await access.answer(world.asked(.input(dev), by: session).id, with: .allow(.session))
        try await world.call(.input(dev), by: session)
        #expect(world.permissions.book?.grants.isEmpty == true)

        await access.endSession(session.id)

        _ = try await world.asked(.input(dev), by: secondSession())
    }

    @Test func aDaysYesEndsAfterADay() async throws {
        let session = try await world.session(client: FakeCodeIdentity.adHoc("/tmp/tool"))
        let dev = try await world.facts(world.machine())
        let question = try await world.asked(.observe(dev), by: session)
        #expect(question.durations == [.day, .session])
        await #expect(throws: ServiceError.self) { try await access.answer(question.id, with: .allow(.always)) }

        try await access.answer(question.id, with: .allow(.day))

        world.clock.advance(minutes: 24 * 60 - 1)
        try await world.call(.observe(dev), by: session)
        world.clock.advance(minutes: 1)
        _ = try await world.asked(.observe(dev), by: session)
    }

    @Test func anUnidentifiedProgramGetsTheSessionOrOnce() async throws {
        let session = try await world.session(client: nil)
        let dev = try await world.facts(world.machine())
        let machine = try await world.asked(.observe(dev), by: session)
        #expect(machine.durations == [.session])
        try await access.answer(machine.id, with: .allow(.session))
        let copy = try await world.asked(.copy("/Users/me/Downloads", .into, on: dev), by: session)
        #expect(copy.durations == [.session, .once])

        let permissions = try await world.person.permissions()
        #expect(permissions.clients.map(\.client.key) == [session.client.key])
        #expect(try await world.person.revoke(RevokeRequest(client: session.client.key)) == 1)
        _ = try await world.asked(.observe(dev), by: session)
    }

    @Test func theYesNamesTheSharedFoldersAndANewOneAsksAgain() async throws {
        let session = try await world.session()
        var dev = try await world.facts(world.machine())
        let code = SharedFolder(name: "Code", folder: URL(filePath: "/Users/me/Code"), readOnly: true)
        dev.shares = [code]
        let question = try await world.asked(.input(dev), by: session)
        #expect(question.detail(in: .english).contains("/Users/me/Code (read-only)"))
        try await access.answer(question.id, with: .allow(.always))
        try await world.call(.input(dev), by: session)

        dev.shares = [SharedFolder(name: "Code", folder: code.folder)]
        _ = try await world.asked(.input(dev), by: session)
        dev.shares = [code, SharedFolder(name: "Out", folder: URL(filePath: "/Users/me/Out"))]
        let wider = try await world.asked(.input(dev), by: session)
        try await access.answer(wider.id, with: .allow(.always))

        try await world.call(.input(dev), by: session)
        dev.shares = []
        try await world.call(.input(dev), by: session)
    }

    // MARK: - Machines the agent makes

    @Test func theMachineMadeYesterdayIsUsedTodayWithoutAQuestion() async throws {
        let session = try await world.session()
        let question = try await world.asked(.makeMachine(.create), by: session)
        #expect(question.title(in: .english) == "Let “claude-code” by Anthropic PBC make virtual machines?")
        try await access.answer(question.id, with: .allow(.always))
        let made = try await world.made(by: session)
        await access.endSession(session.id)
        world.clock.advance(minutes: 24 * 60)

        let next = try await secondSession()

        try await world.call(.input(made), .delete(made, by: next.client.key), by: next)
        #expect(
            try await world.person.permissions().made == [MadeMachine(machine: made.id, client: next.client.key)])
        #expect(try await access.permissions().questions.isEmpty)
    }

    @Test func aCloneIsItsMakersWithoutItsSourcesYes() async throws {
        let session = try await world.session()
        let dev = try await world.facts(world.machine())
        try await world.grant(.newMachines)
        #expect(try await world.asked(.makeMachine(.clone, from: dev), by: session).subject.machine == dev.id)
        try await world.grant(.machine(dev.id))
        try await world.call(.makeMachine(.clone, from: dev), by: session)
        let clone = try await world.facts(
            world.supervisor.clone(CloneRequest(source: "dev", name: "copy", creator: session.client.key)))

        _ = try await world.person.revoke(RevokeRequest(client: "claude-code", target: .machine(dev.id)))

        try await world.call(.input(clone), by: session)
        _ = try await world.asked(.input(dev), by: session)
    }

    @Test func withoutLeaveToMakeMachinesWhatItMadeAsks() async throws {
        let session = try await world.session()
        let made = try await world.made(by: session)
        try await world.grant(.newMachines)
        try await world.call(.input(made), by: session)

        _ = try await world.person.revoke(RevokeRequest(client: "claude-code", target: .newMachines))

        _ = try await world.asked(.input(made), by: session)
        #expect(try await world.person.permissions().made.isEmpty)
    }

    @Test func aFolderSharedWithAMadeMachineAsks() async throws {
        let session = try await world.session()
        var made = try await world.made(by: session)
        try await world.grant(.newMachines)
        made.shares = [SharedFolder(name: "Code", folder: URL(filePath: "/Users/me/Code"))]

        _ = try await world.asked(.input(made), by: session)
    }

    // A trajectory run's clone lends every client what it holds on the source, as it holds it now (ADR-0203).
    @Test func aRunsCloneLendsTheSourcesAccess() async throws {
        let session = try await world.session()
        let dev = try await world.facts(world.machine())
        let plain = try await world.facts(world.supervisor.clone(CloneRequest(source: "dev", name: "plain")))
        let lent = try await world.facts(
            world.supervisor.clone(CloneRequest(source: "dev", name: "run-1", sharesSourceAccess: true)))
        _ = try await world.asked(.input(lent), by: session)

        try await world.grant(.machine(dev.id))

        try await world.call(.input(lent), by: session)
        _ = try await world.asked(.input(plain), by: session)
        try await world.grant(.machine(dev.id), viewOnly: true)
        await #expect(throws: ServiceError.self) { try await world.call(.input(lent), by: session) }
    }

    // MARK: - Folders and one-time answers

    @Test func aFoldersYesIsForEveryMachineAndOneWay() async throws {
        let session = try await world.session()
        let dev = try await world.facts(world.machine())
        let other = try await world.facts(world.machine("other"))
        try await world.grant(.machine(dev.id))
        try await world.grant(.machine(other.id))
        let question = try await world.asked(.copy("/Users/me/Downloads", .into, on: dev), by: session)
        #expect(question.durations == [.always, .once])
        #expect(
            question.title(in: .english) == "Let “claude-code” by Anthropic PBC copy files into “Downloads”?")

        try await access.answer(question.id, with: .allow(.always))

        try await world.call(.copy("/Users/me/Downloads", .into, on: dev), by: session)
        try await world.call(.copy("/Users/me/Downloads/later", .into, on: other), by: session)
        _ = try await world.asked(.copy("/Users/me/Downloads", .from, on: dev), by: session)
        _ = try await world.asked(.copy("/Users/me/Documents", .into, on: dev), by: session)
    }

    @Test func copiesOfOneCallNeedOneAnswerForEachFolder() async throws {
        let session = try await world.session()
        let dev = try await world.facts(world.machine())
        try await world.grant(.machine(dev.id))
        let into = AgentOperation.copy("/Users/me/Downloads", .into, on: dev)
        let from = AgentOperation.copy("/Users/me/Documents", .from, on: dev)
        let call = [into, into, from, into, from]

        let first = try await world.question(
            world.ticket { _ = try await access.authorize(call, for: session) })
        try await access.answer(first.id, with: .allow(.once))
        let second = try await world.question(
            world.ticket { _ = try await access.authorize(call, for: session) })
        #expect(second.subject == .folder(path: "/Users/me/Documents", access: .from))
        try await access.answer(second.id, with: .allow(.once))

        let once = try await access.authorize(call, for: session)
        #expect(once.count == 2)
        #expect(await access.use(once))
        #expect(await !access.use(once), "an answer for one call is used once")
        _ = try await world.asked(into, by: session)
    }

    // One press must not open the home folder, whatever is copied (ADR-0282 point 1).
    @Test(arguments: [
        "/Users/me/notes.txt", "/Users/me/new/deep.txt", "/Users/me/.zshrc", "/Users/me/Library/notes.txt",
        "/nowhere/x", "/Volumes/None/x",
    ]) func anItemOfAWideFolderIsAskedAboutAloneForThisTime(_ path: String) async throws {
        let session = try await world.session()
        world.files.addFolder("/")
        world.files.addFolder("/Volumes")
        world.files.addFolder("/Users/me/Library")
        for access in FolderAccess.allCases {
            let question = try await world.asked(.copy(access, world.access.place(of: path, access)), by: session)
            #expect(question.subject == .file(path: path, access: access))
            #expect(question.durations == [.once] && question.detail(in: .english) == path)
            await #expect(throws: ServiceError.self) {
                try await world.access.answer(question.id, with: .allow(.always))
            }
        }
    }

    @Test(arguments: [
        "/", "/Users", "/Users/me", "/Users/me/Library", "/Volumes", "/Users/me/.ssh", "/Users/me/.config/app",
        "/Users/me/site/.git", "/Users/me/Library/LaunchAgents", "/Users/me/Library/Application Support/x",
        "/Users/me/Library/CloudStorage/x/.ssh",
    ]) func aWideOrHiddenFolderIsAllowedForThisTimeOnly(_ path: String) async throws {
        let session = try await world.session()
        world.files.addFolder(path)
        let question = try await world.asked(.copy(.from, world.access.place(of: path, .from)), by: session)
        #expect(question.subject == .folder(path: path, access: .from, onlyOnce: true))
        #expect(question.durations == [.once])
    }

    @Test(arguments: ["Mobile Documents", "Mobile Documents/com~apple~CloudDocs/Work", "CloudStorage/x"])
    func aFolderOfACloudInLibraryIsAllowedForGood(_ folder: String) async throws {
        let session = try await world.session()
        let path = "/Users/me/Library/" + folder
        world.files.addFolder(path)
        let question = try await world.asked(.copy(.from, world.access.place(of: path, .from)), by: session)
        #expect(question.subject == .folder(path: path, access: .from))
        #expect(question.durations == [.always, .once])
    }

    @Test func aFileInLaunchAgentsAsksForItsFolderOnce() throws {
        let folder = "/Users/me/Library/LaunchAgents"
        world.files.addFolder(folder)
        #expect(
            try world.access.place(of: folder + "/x.plist", .into)
                == .folder(path: folder, access: .into, onlyOnce: true))
    }

    // The same folders by the data volume's own paths, which realpath leaves as they are.
    @Test func aWideFolderIsWideByItsOtherPath() async throws {
        world.files.firmlink("/Users", to: "/System/Volumes/Data/Users")
        let data = "/System/Volumes/Data/Users/me"
        world.files.addFolder(data)
        world.files.addFolder(data + "/.ssh")
        #expect(
            try world.access.place(of: data + "/a.txt", .into) == .file(path: data + "/a.txt", access: .into))
        #expect(
            try world.access.place(of: data + "/.ssh/id", .from)
                == .folder(path: data + "/.ssh", access: .from, onlyOnce: true))
    }

    @Test func aYesForOneItemIsForNoOther() async throws {
        let session = try await world.session()
        let place = { (path: String) in try world.access.place(of: path, .into) }
        let one = AgentOperation.copy(.into, try place("/Users/me/a"))
        let inside = AgentOperation.copy(.into, try place("/Users/me/a/b"))
        let other = AgentOperation.copy(.into, try place("/Users/me/b"))
        let from = AgentOperation.copy(.from, try world.access.place(of: "/Users/me/a", .from))
        try await world.access.answer(world.asked(one, by: session).id, with: .allow(.once))

        for another in [inside, other, from] {
            let asked = try await world.asked(one, another, by: session)
            #expect(asked.subject == another.needs[0], "in the same call")
        }
        try await world.call(one, by: session)

        _ = try await world.asked(one, by: session)
    }

    @Test func aGrantOnPurposeForAWideFolderCoversWhatIsInIt() async throws {
        let session = try await world.session()
        world.files.addFolder("/Users/me/.ssh")
        try await world.grant(.folder(path: "/Users/me", access: .from), for: .always)

        for path in ["/Users/me", "/Users/me/notes.txt", "/Users/me/.ssh/config", "/Users/me/Downloads/a"] {
            try await world.call(.copy(.from, world.access.place(of: path, .from)), by: session)
        }
        _ = try await world.asked(.copy(.into, world.access.place(of: "/Users/me/x", .into)), by: session)
    }

    @Test func anAnswerForOneCallDoesNotWaitForever() async throws {
        let session = try await world.session()
        let dev = try await world.facts(world.machine())
        try await access.answer(
            world.asked(.delete(dev, by: session.client.key), by: session).id, with: .allow(.once))

        world.clock.advance(minutes: 10)

        _ = try await world.asked(.delete(dev, by: session.client.key), by: session)
    }

    @Test func forwardsDestinationsDevicesAndDeletesAskEachTime() async throws {
        let session = try await world.session()
        let dev = try await world.facts(world.machine())
        try await world.grant(.machine(dev.id), for: .always)
        let web = PortForward(hostPort: 8080, guestPort: 80)
        let rule = try EgressRule("example.com")
        let mouse = USBDeviceKey(vendorID: 0x046D, productID: 0xC52B, serial: "1", name: "Receiver")

        for (operation, title) in [
            (AgentOperation.forward(dev, adding: [web]), "forward port 8080 of this Mac to “dev”?"),
            (.egress(dev, requesting: EgressRequest(rule: rule, reason: "packages")), "connect “dev” to example.com?"),
            (.usb(dev, attaching: mouse), "attach “Receiver” to “dev”?"),
            (.delete(dev, by: session.client.key), "Delete “dev”?"),
        ] {
            let question = try await world.asked(operation, by: session)
            #expect(question.title(in: .english).hasSuffix(title) && question.durations == [.once])
            try await access.answer(question.id, with: .allow(.once))
            try await world.call(operation, by: session)
            _ = try await world.asked(operation, by: session)
        }
    }

    // MARK: - Shared questions

    @Test func twoSessionsShareAQuestionAndItsAnswer() async throws {
        let first = try await world.session()
        let second = try await secondSession()
        let dev = try await world.facts(world.machine())
        let delete = AgentOperation.delete(dev, by: first.client.key)
        let asked = try await world.asked(delete, by: first)
        #expect(try await world.asked(delete, by: second).id == asked.id)
        #expect(try await access.permissions().questions.count == 1)

        try await access.answer(asked.id, with: .allow(.once))

        for session in [first, second] {
            #expect(try await world.isOver(asked, for: session))
            try await world.call(delete, by: session)
        }
    }

    @Test func anotherClientsQuestionIsItsOwn() async throws {
        let session = try await world.session()
        let codex = try await world.session(501, client: AgentWorld.codex, clientProcess: 301)
        let dev = try await world.facts(world.machine())
        let asked = try await world.asked(.observe(dev), by: session)

        await #expect(throws: ServiceError.self) { _ = try await world.isOver(asked, for: codex) }
        #expect(try await world.asked(.observe(dev), by: codex).id != asked.id)
        try await access.answer(asked.id, with: .deny)
        #expect(try await access.permissions().questions.count == 1)
    }

    @Test func aQuestionThatChangedIsAskedAnew() async throws {
        let session = try await world.session()
        var dev = try await world.facts(world.machine())
        let asked = try await world.asked(.observe(dev), by: session)

        dev.name = "work"
        let renamed = try await world.asked(.observe(dev), by: session)

        #expect(renamed.id != asked.id)
        await #expect(throws: ServiceError.self) { try await access.answer(asked.id, with: .allow(.always)) }
        #expect(try await access.permissions().questions.map(\.id) == [renamed.id])
    }

    // MARK: - Don't Allow, expiry and cancellation

    @Test func dontAllowHoldsForTenMinutesForThatAlone() async throws {
        let session = try await world.session()
        let dev = try await world.facts(world.machine())
        try await world.grant(.machine(dev.id))
        let copy = AgentOperation.copy("/Users/me/Downloads", .into, on: dev)
        let asked = try await world.asked(copy, by: session)

        try await access.answer(asked.id, with: .deny)

        let until = world.clock.now.addingTimeInterval(10 * 60)
        await #expect(throws: ServiceError.approvalRefused(asked.title(in: .english), until: until)) {
            try await world.call(copy, by: session)
        }
        try await world.call(.input(dev), by: session)
        _ = try await world.asked(.copy("/Users/me/Documents", .into, on: dev), by: session)
        world.clock.advance(minutes: 10)
        #expect(try await world.asked(copy, by: session).id != asked.id)
    }

    @Test func aCallThatWouldBeRefusedAsksNothingElse() async throws {
        let session = try await world.session()
        let dev = try await world.facts(world.machine())
        let copy = AgentOperation.copy("/Users/me/Downloads", .into)
        try await access.answer(world.asked(copy, by: session).id, with: .deny)

        await #expect(throws: ServiceError.self) { try await world.call(.input(dev), copy, by: session) }

        #expect(try await access.permissions().questions.isEmpty)
    }

    @Test func anExpiredQuestionIsAskedAgainByTheNextCall() async throws {
        let session = try await world.session()
        let dev = try await world.facts(world.machine())
        let asked = try await world.asked(.observe(dev), by: session)
        #expect(try await !world.isOver(asked, for: session))

        world.clock.advance(minutes: 10)

        #expect(try await world.isOver(asked, for: session))
        #expect(try await world.asked(.observe(dev), by: session).id != asked.id)
    }

    @Test func aQuestionNothingWaitsForClosesAfterThirtySeconds() async throws {
        let session = try await world.session()
        let dev = try await world.facts(world.machine())
        let asked = try await world.asked(.observe(dev), by: session)
        world.clock.advance(minutes: 0.4)
        _ = try await access.waitForApproval(asked.id, for: session, waiting: .zero, keepingOpen: false)
        world.clock.advance(minutes: 0.4)
        #expect(try await access.permissions().questions.map(\.id) == [asked.id])

        world.clock.advance(minutes: 0.1)

        #expect(try await access.permissions().questions.isEmpty)
        await #expect(throws: ServiceError.self) { try await access.answer(asked.id, with: .allow(.always)) }
    }

    @Test func theLastWaitKeepsTheQuestionOpen() async throws {
        let session = try await world.session()
        let dev = try await world.facts(world.machine())
        let asked = try await world.asked(.observe(dev), by: session)
        #expect(try await !world.isOver(asked, for: session))

        world.clock.advance(minutes: 9)

        #expect(try await world.asked(.observe(dev), by: session).id == asked.id)
    }

    @Test func aQuestionOutlivesItsLastSessionByThirtySeconds() async throws {
        let session = try await world.session()
        let dev = try await world.facts(world.machine())
        let asked = try await world.asked(.observe(dev), by: session)
        #expect(try await !world.isOver(asked, for: session))

        await access.endSession(session.id)

        #expect(try await access.permissions().questions.map(\.id) == [asked.id])
        world.clock.advance(minutes: 0.5)
        #expect(try await access.permissions().questions.isEmpty)
    }

    @Test func oneAnswerWins() async throws {
        let session = try await world.session()
        let dev = try await world.facts(world.machine())
        let asked = try await world.asked(.observe(dev), by: session)

        let answered = await withTaskGroup(of: Bool.self) { group in
            for answer in [ApprovalAnswer.deny, .allow(.always), .deny, .allow(.session)] {
                group.addTask { (try? await access.answer(asked.id, with: answer)) != nil }
            }
            return await group.reduce(into: 0) { $0 += $1 ? 1 : 0 }
        }

        #expect(answered == 1)
    }

    // MARK: - End Session and Undo

    @Test func endingASessionTakesThatClientsYesForThatMachine() async throws {
        let session = try await world.session()
        let codex = try await world.session(501, client: AgentWorld.codex, clientProcess: 301)
        let made = try await world.made(by: session)
        let dev = try await world.facts(world.machine())
        try await world.grant(.newMachines)
        for machine in [made.id, dev.id] {
            try await world.grant(.machine(machine), for: .always)
            try await world.grant(.machine(machine), to: AgentWorld.codex.executable, for: .always)
        }

        try await access.sessionEnded(on: made.id, client: session.client.key)

        let question = try await world.asked(.input(made), by: session)
        #expect(question.subject == .machine(made.id, name: "made", shares: []))
        try await world.call(.input(made), by: codex)
        try await world.call(.input(dev), by: session)
        try await access.answer(question.id, with: .allow(.always))
        try await world.call(.input(made), by: session)
    }

    // MARK: - View Only

    @Test func viewOnlyLooksAndNeverAsks() async throws {
        let session = try await world.session()
        let made = try await world.made(by: session)
        try await world.grant(.newMachines)

        try await world.grant(.machine(made.id), viewOnly: true, for: .always)

        try await world.call(.observe(made), .readFiles(made), by: session)
        for operation in [AgentOperation.input(made), .control(made), .delete(made, by: session.client.key)] {
            do {
                try await world.call(operation, by: session)
                Issue.record("\(operation.kind) changes a machine set to View Only.")
            } catch ServiceError.notPermitted(let denial) {
                #expect(denial.reason == .viewOnly)
            }
        }
        #expect(try await access.permissions().questions.isEmpty)
        #expect(await access.agents(reaching: made).map(\.viewOnly) == [true])

        try await world.grant(.machine(made.id), for: .always)
        try await world.call(.input(made), by: session)
    }

    // MARK: - The person's grants

    @Test func aGrantAnswersTheQuestionsItCovers() async throws {
        let session = try await world.session()
        let dev = try await world.facts(world.machine())
        let made = try await world.made(by: session)
        let machine = try await world.asked(.input(dev), by: session)
        let mine = try await world.asked(.input(made), by: session)
        let folder = try await world.asked(.copy("/Users/me/Downloads/new", .into), by: session)
        let delete = try await world.asked(.delete(dev, by: session.client.key), by: session)

        try await world.grant(.machine(dev.id))
        #expect(try await world.isOver(machine, for: session))
        #expect(try await !world.isOver(mine, for: session))
        try await world.grant(.newMachines)
        #expect(try await world.isOver(mine, for: session))
        try await world.grant(Self.downloads)
        #expect(try await world.isOver(folder, for: session))
        #expect(try await access.permissions().questions.map(\.id) == [delete.id])
    }

    @Test func everythingAQuestionAsksCanBeAllowedAhead() async throws {
        let session = try await world.session()
        let dev = try await world.facts(world.machine())
        let web = PortForward(hostPort: 8080, guestPort: 80)
        let rule = try EgressRule("example.com")
        let receiver = USBDeviceKey(vendorID: 0x046D, productID: 0xC52B, serial: "1", name: "Receiver")
        for target: PermissionTarget in [
            .newMachines, .machine(dev.id), Self.downloads, .forward(dev.id, web), .destination(dev.id, rule),
            .usb(dev.id, USBDeviceSelector(vendorID: 0x046D, productID: 0xC52B)), .deletion(dev.id),
        ] {
            try await world.grant(target)
        }

        for _ in 1...2 {
            try await world.call(
                .makeMachine(.clone, from: dev), .copy("/Users/me/Downloads", .into, on: dev),
                .forward(dev, adding: [web]), .egress(dev, requesting: EgressRequest(rule: rule, reason: "packages")),
                .usb(dev, attaching: receiver), .delete(dev, by: session.client.key), by: session)
        }
    }

    @Test func aGrantTakesThePlaceOfTheClientsOnItsTarget() async throws {
        let session = try await world.session()
        let dev = try await world.facts(world.machine())
        let asked = try await world.asked(.input(dev), by: session)
        try await access.answer(asked.id, with: .allow(.session))
        try await world.grant(.machine(dev.id), to: AgentWorld.codex.executable, for: .always)

        try await world.grant(.machine(dev.id), viewOnly: true)
        try await world.grant(.machine(dev.id), for: .always)

        let claude = try await access.permissions().grants.filter { $0.clientKey == session.client.key }
        #expect(claude.map(\.duration) == [.always] && claude.map(\.viewOnly) == [false])
        #expect(try await access.permissions().grants.count == 2)
    }

    @Test func aGrantEndsARefusal() async throws {
        let session = try await world.session()
        let dev = try await world.facts(world.machine())
        try await access.answer(world.asked(.input(dev), by: session).id, with: .deny)

        try await world.grant(.machine(dev.id))

        try await world.call(.input(dev), by: session)
    }

    @Test func aFolderThatIsNotThereIsNotAllowed() async throws {
        _ = try await world.session()
        await #expect(throws: ServiceError.self) {
            try await world.grant(.folder(path: "/Users/me/Downloads/none", access: .into))
        }
    }

    // An ad hoc program gets a new key with each build and keeps its name.
    @Test func aNameTwoBuildsShare() async throws {
        let node = "/opt/homebrew/bin/node"
        world.identities.sign(file: node, as: FakeCodeIdentity.adHoc(node, hash: String(repeating: "1", count: 40)))
        try await world.grant(.newMachines, to: node)
        let current = FakeCodeIdentity.adHoc(node, hash: String(repeating: "2", count: 40))
        world.identities.sign(file: node, as: current)

        #expect(try await world.grant(.newMachines, to: node).clientKey == AgentClient(signature: current).key)
        await #expect(throws: ServiceError.self) { try await world.grant(.newMachines, to: "node") }
        #expect(try await world.person.revoke(RevokeRequest(client: "node")) == 2)
    }

    @Test func deletingAMachineDropsWhatWasAllowedOnIt() async throws {
        let session = try await world.session()
        let dev = try await world.facts(world.machine())
        try await world.grant(.machine(dev.id), for: .always)
        try await world.grant(.deletion(dev.id), for: .always)
        let asked = try await world.asked(
            .forward(dev, adding: [PortForward(hostPort: 8080, guestPort: 80)]), by: session)

        try await world.supervisor.deleteMachine(named: "dev")

        #expect(world.permissions.book?.grants.isEmpty == true)
        #expect(try await world.isOver(asked, for: session))
    }

    // The book's write fails: the stored grants and the session's stay as they were.
    @Test func aFailedWriteChangesNothing() async throws {
        let session = try await world.session()
        let dev = try await world.facts(world.machine())
        try await access.answer(world.asked(.input(dev), by: session).id, with: .allow(.session))
        let before = try await access.permissions().grants
        world.permissions.fail("The volume is full.")

        await #expect(throws: ServiceError.self) { try await world.grant(.machine(dev.id), viewOnly: true) }

        world.permissions.fail(nil)
        #expect(try await access.permissions().grants == before)
        try await world.call(.input(dev), by: session)
    }

    // MARK: - Limits of the session

    @Test func theProfileBoundsWhatThePersonAllowed() async throws {
        let session = try await world.session(profile: .readOnly)
        let dev = try await world.facts(world.machine())
        try await world.grant(.machine(dev.id))

        try await world.call(.observe(dev), by: session)
        await #expect(
            throws: ServiceError.notPermitted(
                PermissionDenial(operation: "typing into dev", reason: .profile(.readOnly)))
        ) {
            try await world.call(.input(dev), by: session)
        }
    }

    // The command-line tool's service holds the sender to the tool, and osmatesd holds the hello's process to it too
    // (ADR-0093 point 11, ADR-0143).
    @Test func theSessionProcessMustRun() async throws {
        try world.runCommandLine(700, parent: 1)

        _ = try await access.openSession(
            AgentSessionHello(processIdentifier: 700, kind: .mcp(profile: .full, reportedName: nil)))
        await #expect(throws: ServiceError.self) {
            try await access.openSession(
                AgentSessionHello(processIdentifier: 701, kind: .mcp(profile: .full, reportedName: nil)))
        }
    }

    // MARK: - The app

    @Test func anAppThatQuitIsOpenedAgainWhileACallWaits() async throws {
        _ = try await world.session()
        let dev = try await world.facts(world.machine())
        let access = AgentAccess(
            store: world.permissions, identities: world.identities, processes: world.processes,
            presenter: world.presenter, files: world.files, library: world.library,
            commandLineIdentifier: FakeCodeIdentity.commandLineIdentifier,
            timing: AgentAccess.Timing(appWaiting: .zero, poll: .milliseconds(1)))
        let opened = try await access.openSession(
            AgentSessionHello(processIdentifier: 500, kind: .mcp(profile: .full, reportedName: nil))
        ).session
        let ticket = try await world.ticket { _ = try await access.authorize([.observe(dev)], for: opened) }
        _ = try await access.approvals(after: nil, waiting: .zero)
        let openings = world.presenter.openings

        _ = try await access.waitForApproval(ticket.id, for: opened, waiting: .milliseconds(20), keepingOpen: false)

        #expect(world.presenter.openings > openings)
    }
}
