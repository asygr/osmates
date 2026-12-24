import Foundation
import OSMatesDomain
import Testing

// A workspace's push and diff are copies, a run's workspace too (ADR-0082 point 13).
@Suite struct AgentOperationWorkspaceTests {
    let dev = MachineFacts(id: VirtualMachineID(), name: "dev")
    var use: ApprovalSubject { .machine(dev.id, name: "dev", shares: []) }

    func classify(_ job: JobRequest) throws -> [AgentOperation] {
        try AgentOperation.classify(
            job, by: "me", media: nil, place: { .folder(path: $0, access: $1) }, machine: { _ in dev })
    }

    @Test func aRunsWorkspaceCopiesItsFolderInAndItsDiffOut() throws {
        var request = RunRequest(
            source: "dev", process: GuestProcessRequest(["make"]), workspace: WorkspaceRequest(folder: "/Users/me/app"),
            diffOutput: "/Users/me/out")
        let copies = try classify(.run(request)).dropFirst()
        #expect(
            copies.flatMap(\.needs) == [
                .folder(path: "/Users/me/app", access: .from), .folder(path: "/Users/me/out", access: .into),
            ])
        #expect(!copies.contains { $0.needsControl }, "copies into the clone")

        // OSMates' own folder takes a diff with no place of its own.
        request.diffOutput = nil
        #expect(try classify(.run(request)).count == 2)
    }

    @Test func pushAndDiffJobsAreCopies() throws {
        let push = try classify(
            .workspacePush(machine: "dev", request: WorkspaceRequest(folder: "/Users/me/app"), replace: false))
        #expect(push.map(\.needs) == [[use, .folder(path: "/Users/me/app", access: .from)]])
        #expect(push[0].needsControl, "into the machine, under its lease")
        let diff = try classify(.workspaceDiff(machine: "dev", output: "/tmp/out"))
        #expect(diff.map(\.needs) == [[use, .folder(path: "/tmp/out", access: .into)]] && !diff[0].needsControl)
        #expect(try classify(.workspaceDiff(machine: "dev", output: nil)).map(\.needs) == [[use]])
    }

    @Test func aPresetsCloneIsAClone() throws {
        let clone = try classify(.cloneMachine(CloneRequest(source: "dev", name: "sbx", preset: .agentSandbox)))
        #expect(clone.map(\.kind) == [.clone] && clone[0].needs == [.newMachines, use])
    }
}
