import Foundation
import OSMatesApplication
import OSMatesDomain
import OSMatesExpectations
import OSMatesPresentation
import OSMatesTesting
import Testing

@MainActor
@Suite(.timeLimit(.minutes(1))) struct PermissionsModelTests {
    typealias Row = PermissionsModel.Row

    static let claude = AgentClient(
        key: "identifier \"com.anthropic.claude-code\"", kind: .team, name: "claude-code",
        organization: "Anthropic PBC", signer: "Developer ID Application: Anthropic PBC (Q6L2SF6YDW)",
        executable: "/Users/alex/.local/bin/claude")
    static let helper = AgentClient(key: "cdhash:ab12", kind: .adHoc, name: "helper", executable: "/tmp/helper")
    static let unidentified = AgentClient(key: "session:7", kind: .unidentified, name: "node")
    static let dev = VirtualMachineID()
    static let other = VirtualMachineID()
    static let made = VirtualMachineID()
    static let now = Date(timeIntervalSince1970: 2_000_000_000)
    static let folder = PermissionTarget.folder(path: "/Users/alex/site", access: .from)

    static func grant(
        _ client: AgentClient, _ target: PermissionTarget, viewOnly: Bool = false, for duration: GrantDuration = .always
    ) -> PermissionGrant {
        do {
            return try PermissionGrant(to: client, on: target, viewOnly: viewOnly, for: duration, at: now)
        } catch {
            preconditionFailure("\(error)")
        }
    }

    static func known(_ client: AgentClient) -> KnownClient {
        KnownClient(client: client, firstSeen: now, lastSeen: now)
    }

    static let permissions = AgentPermissions(
        clients: [known(claude), known(helper)],
        grants: [
            grant(claude, folder), grant(claude, .machine(dev), viewOnly: true), grant(claude, .newMachines),
            grant(helper, .machine(other), for: .day),
        ],
        machineNames: [dev: "dev", other: "other", made: "made"], made: [MadeMachine(machine: made, client: claude.key)]
    )

    let access = FakeAgentAccess(Self.permissions)

    func model(at date: Date = now) async -> PermissionsModel {
        let model = PermissionsModel(access: access, now: { date })
        await model.load()
        return model
    }

    static func id(_ client: AgentClient, _ target: PermissionTarget) -> Row.ID {
        Row.ID(client: client.key, target: target)
    }

    @Test func eachAgentListsWhatItMayDo() async throws {
        let model = await model()
        #expect(model.groups.map(\.id) == [Self.claude.key, Self.helper.key])
        #expect(
            model.groups.first?.rows == [
                Row(id: Self.id(Self.claude, .newMachines), lasting: .always),
                Row(id: Self.id(Self.claude, .machine(Self.dev)), viewOnly: true, lasting: .always),
                Row(id: Self.id(Self.claude, .machine(Self.made)), lasting: .always, isMade: true),
                Row(id: Self.id(Self.claude, Self.folder), lasting: .always),
            ])
        #expect(
            model.groups.last?.rows == [
                Row(
                    id: Self.id(Self.helper, .machine(Self.other)),
                    lasting: .until(Self.now.addingTimeInterval(24 * 3600)))
            ])
    }

    @Test func aGrantThatEndedIsNotListed() async {
        let model = await model(at: Self.now.addingTimeInterval(25 * 3600))
        #expect(model.groups.last?.rows.isEmpty == true && model.groups.first?.rows.count == 4)
    }

    @Test func viewOnlyHoldsOverAMachineTheAgentMade() async throws {
        access.permissionsShown.grants.append(Self.grant(Self.claude, .machine(Self.made), viewOnly: true))
        let model = await model()
        let row = try #require(model.row(.row(Self.id(Self.claude, .machine(Self.made)))))
        #expect(row.viewOnly && row.isMade && row.lasting == .always)
    }

    static func waiting() -> (copy: WaitingQuestion, create: WaitingQuestion, paired: WaitingQuestion) {
        func question(_ sequence: UInt64, _ client: AgentClient, _ subject: ApprovalSubject) -> ApprovalRequest {
            ApprovalRequest(sequence: sequence, client: client, subject: subject, createdAt: now)
        }
        return (
            WaitingQuestion(question(1, helper, .machine(other, name: "other", shares: []))),
            WaitingQuestion(question(2, claude, .newMachines)),
            WaitingQuestion(
                question(3, claude, .machine(other, name: "windows", shares: [])), mac: RemoteDeviceID(),
                macName: "Mac mini")
        )
    }

    @Test func theSearchFindsAgentsByNameDeveloperMachineOrFolder() async {
        let model = await model()
        #expect(model.groups(matching: " ").count == 2)
        #expect(model.groups(matching: "anthropic").map(\.rows.count) == [4], "every row of the agent")
        #expect(model.groups(matching: "OTHER").map(\.id) == [Self.helper.key])
        #expect(model.groups(matching: "claude dev").first?.rows.map(\.id.target) == [.machine(Self.dev)])
        #expect(model.groups(matching: "site").first?.rows.map(\.id.target) == [Self.folder])
        #expect(model.groups(matching: "helper dev").isEmpty)
    }

    @Test func theSearchFindsQuestionsByAgentMachineOrMac() async {
        let (copy, create, paired) = Self.waiting()
        let questions = [copy, create, paired]
        let model = await model()
        #expect(model.waiting(questions, matching: "") == questions)
        #expect(model.waiting(questions, matching: "other") == [copy])
        #expect(model.waiting(questions, matching: "Anthropic") == [create, paired])
        #expect(model.waiting(questions, matching: "mini") == [paired])
    }

    // A paired Mac's machines are none of this Mac's.
    @Test func theMachinePickerKeepsOneMachinesRowsAndQuestions() async {
        let (copy, create, paired) = Self.waiting()
        let model = await model()
        model.machine = Self.other
        #expect(model.groups(matching: "").map(\.id) == [Self.helper.key])
        #expect(model.waiting([copy, create, paired], matching: "") == [copy])
        model.machine = Self.made
        #expect(model.groups(matching: "").first?.rows.map(\.isMade) == [true])
    }

    @Test func thePickerListsTheLibraryThenTheOtherMachinesOsmatesdNames() async {
        let model = await model()
        let filter = model.machineFilter(library: [(id: Self.dev, name: "dev")])
        let names = filter.choices.compactMap { choice -> String? in
            if case .machine(let machine) = choice { machine.name } else { nil }
        }
        #expect(filter.choices.first == .all && names == ["dev", "made", "other"])
    }

    @Test func eachRowNamesItsAgent() async {
        let (copy, create, paired) = Self.waiting()
        let model = await model()
        #expect(model.agent(of: .row(Self.id(Self.claude, .newMachines)), among: []) == Self.claude)
        #expect(model.agent(of: .question(copy.id), among: [copy]) == Self.helper)
        #expect(model.agent(of: .agent(Self.helper.key), among: []) == Self.helper)
        #expect(model.agent(of: nil, among: []) == nil)
        #expect(model.known(of: .question(create.id), among: [create, paired]) != nil)
        #expect(model.known(of: .question(paired.id), among: [create, paired]) == nil, "its dates are that Mac's")
        #expect(model.agent(of: .question(paired.id), among: [create, paired]) == Self.claude)
    }

    @Test func aNewPermissionNeedsAnAgentAndAPlace() async {
        let model = await model()
        var editor = GrantEditor()
        #expect(editor.isNew && editor.picksPlace && editor.request == nil)
        #expect(!(await model.save(&editor)))
        editor.agent = .known(Self.claude)
        #expect(editor.request == nil && editor.duration == .always)
        editor.place = .machine(Self.other)
        editor.viewOnly = true
        #expect(await model.save(&editor))
        editor.place = .folder("/Users/alex/out")
        editor.access = .into
        #expect(await model.save(&editor))
        #expect(
            access.grants == [
                GrantRequest(
                    client: Self.claude.key, target: .machine(Self.other), viewOnly: true, duration: .always),
                GrantRequest(
                    client: Self.claude.key, target: .folder(path: "/Users/alex/out", access: .into),
                    duration: .always),
            ])
    }

    @Test func durationsFollowTheSignature() {
        var editor = GrantEditor(place: .machine(Self.dev))
        #expect(editor.durations == [.always, .day] && !editor.picksPlace)
        editor.agent = .known(Self.helper)
        #expect(editor.durations == [.day] && editor.duration == .day)
        #expect(GrantEditor(for: Self.helper).duration == .day)
        #expect(!PermissionsModel.isEditable(Self.unidentified))
        #expect(!PermissionsModel.isEditable(.guest(of: Self.dev, named: "dev")))
    }

    // osmatesd reads the signature of the program at the path when it grants.
    @Test func aChosenProgramIsAllowedByItsPath() async {
        let model = await model()
        var editor = GrantEditor(place: .newMachines)
        editor.agent = .program("/tmp/notes.txt")
        access.fail(.invalidInput("/tmp/notes.txt cannot be read as a program: not signed"))
        #expect(!(await model.save(&editor)))
        #expect(editor.problem?.description.contains("cannot be read as a program") == true)
        access.fail(nil)
        #expect(await model.save(&editor))
        #expect(editor.problem == nil)
        #expect(access.grants == [GrantRequest(client: "/tmp/notes.txt", target: .newMachines, duration: .always)])
    }

    @Test func editingSendsOnlyAChange() async throws {
        let model = await model()
        let row = try #require(model.row(.row(Self.id(Self.claude, .machine(Self.dev)))))
        var editor = try #require(model.editor(of: row))
        #expect(!editor.isNew && editor.viewOnly && editor.request == nil)
        editor.viewOnly = false
        #expect(await model.save(&editor))
        #expect(
            access.grants == [
                GrantRequest(client: Self.claude.key, target: .machine(Self.dev), duration: .always)
            ])
    }

    @Test func onlyMachinesAndFoldersAreEdited() async throws {
        let forward = PermissionTarget.forward(
            Self.dev, try PortForward(parsing: "8080:80"))
        access.permissionsShown.grants.append(Self.grant(Self.claude, forward))
        let model = await model()
        let rows = try #require(model.groups.first?.rows)
        #expect(rows.filter { !model.canEdit($0) }.map(\.id.target) == [forward])
    }

    @Test func removingTakesTheRowAndEverythingTheAgent() async {
        let model = await model()
        await model.remove(Self.id(Self.claude, .machine(Self.made)))
        #expect(model.groups.first?.rows.map(\.id.target) == [.newMachines, .machine(Self.dev), Self.folder])
        await model.removeAll(client: Self.claude.key)
        #expect(model.groups.first?.rows.isEmpty == true && model.groups.last?.rows.count == 1)
        #expect(
            access.revokes == [
                RevokeRequest(client: Self.claude.key, target: .machine(Self.made)),
                RevokeRequest(client: Self.claude.key),
            ])
    }

    @Test func aRefusedRemovalIsTheWindowsFailure() async {
        let model = await model()
        access.fail(.invalidInput("no"))
        await model.remove(Self.id(Self.claude, .newMachines))
        #expect(model.failure?.action == .remove && model.groups.first?.rows.count == 4)
    }

    @Test func aLaterFailedReadKeepsTheRowsAndSaysSo() async {
        let model = await model()
        access.fail(.invalidInput("no"))
        await model.load()
        #expect(model.isLoaded && model.problem != nil && model.groups.count == 2)
        access.fail(nil)
        await model.load()
        #expect(model.problem == nil)
    }

    @Test func aFirstFailedReadIsNotLoaded() async {
        access.fail(.invalidInput("no"))
        let model = await model()
        #expect(!model.isLoaded && model.problem != nil)
    }

    @Test func followingReadsAgainUntilItsTaskEnds() async throws {
        let now = Self.now
        let model = PermissionsModel(
            access: access, now: { now }, timing: PermissionsModel.Timing(refresh: .milliseconds(10)))
        let following = Task { await model.follow() }
        try await eventually(timeout: .seconds(10)) { model.groups.count == 2 }
        access.permissionsShown.clients.removeLast()
        try await eventually(timeout: .seconds(10)) { model.groups.count == 1 }
        following.cancel()
        await following.value
    }
}
