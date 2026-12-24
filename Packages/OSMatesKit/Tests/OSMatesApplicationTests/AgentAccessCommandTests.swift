import Foundation
import OSMatesApplication
import OSMatesDomain
import OSMatesExpectations
import OSMatesTesting
import Synchronization
import Testing

// `osmates agent`'s sessions: the client's process above each command, held as an `osmates mcp` session is
// (ADR-0143).
extension AgentAccessTests {
    // Claude Code (300) runs commands through zsh (400).
    func claudeWithShell() throws {
        world.processes.run(300, startedAt: Date(timeIntervalSince1970: 300), parent: 1)
        world.processes.run(400, startedAt: Date(timeIntervalSince1970: 400), parent: 300)
        world.identities.sign(try #require(world.processes.owner(300)), as: AgentWorld.claude)
        world.identities.sign(try #require(world.processes.owner(400)), as: FakeCodeIdentity.platform("/bin/zsh"))
    }

    @Test func aCommandSessionIsTheClientsProcess() async throws {
        try claudeWithShell()

        let first = try await world.command(600, parent: 400)
        let second = try await world.command(601, parent: 400)

        let claude = try #require(world.processes.owner(300))
        #expect(first.isNew && !second.isNew)
        #expect(first.session.id == .process(claude) && second.session == first.session)
        #expect(first.session.transport == .command && first.session.profile == .full)
        #expect(first.session.client.name == "claude-code" && first.session.client.reportedName == nil)
        #expect(world.processes.watches(of: 300) == 1, "the client is watched once")
    }

    @Test func aCommandSessionEndsWithItsClient() async throws {
        try claudeWithShell()
        let ended = Mutex<[AgentSession]>([])
        access.whenSessionEnds { session in ended.withLock { $0.append(session) } }
        let session = try await world.command(600, parent: 400).session
        let dev = try await world.facts(world.machine())
        try await access.answer(world.asked(.observe(dev), by: session).id, with: .allow(.session))
        try await world.call(.observe(dev), by: session)

        world.processes.exit(600)
        #expect(ended.withLock { $0 }.isEmpty, "a command's exit leaves its session")
        world.processes.exit(300)
        try await eventually(timeout: .milliseconds(2500), every: .milliseconds(5)) { !ended.withLock { $0 }.isEmpty }

        #expect(ended.withLock { $0 } == [session])
        #expect(try await access.permissions().grants.isEmpty)
    }

    // launchd above the command, as from a LaunchAgent's script or Terminal, which is part of macOS.
    @Test func anUnidentifiedCommandIsRefused() async throws {
        world.processes.run(400, startedAt: Date(timeIntervalSince1970: 400), parent: 1)
        world.identities.sign(try #require(world.processes.owner(400)), as: FakeCodeIdentity.platform("/bin/zsh"))

        await #expect(
            throws: ServiceError.notPermitted(
                PermissionDenial(operation: "an agent's session", reason: .unidentifiedClient))
        ) {
            _ = try await world.command(600, parent: 400)
        }
        #expect(world.permissions.saves == 0)
        let session = try await access.openSession(
            AgentSessionHello(processIdentifier: 600, kind: .mcp(profile: .full, reportedName: nil))
        ).session
        #expect(session.client.kind == .unidentified && session.id.process?.processIdentifier == 600)
    }

    @Test func aHelloFromAnotherProgramIsRefused() async throws {
        try claudeWithShell()
        world.processes.run(600, startedAt: Date(timeIntervalSince1970: 600), parent: 400)
        world.identities.sign(try #require(world.processes.owner(600)), as: FakeCodeIdentity.adHoc("/tmp/osmates"))

        for kind in [AgentSessionHello.Kind.command, .mcp(profile: .full, reportedName: "Claude Code")] {
            await #expect(throws: ServiceError.self, "\(kind)") {
                _ = try await access.openSession(AgentSessionHello(processIdentifier: 600, kind: kind))
            }
        }
        #expect(world.permissions.saves == 0)
    }

    @Test func anEndedSessionActsOnNothing() async throws {
        try claudeWithShell()
        let session = try await world.command(600, parent: 400).session
        let dev = try await world.facts(world.machine())
        try await world.allowUse()
        try await world.call(.observe(dev), by: session)
        let asked = world.presenter.openings

        world.processes.exit(300)
        try await eventually(timeout: .milliseconds(2500), every: .milliseconds(5)) {
            await access.session(session.id) == nil
        }

        await #expect(
            throws: ServiceError.notPermitted(PermissionDenial(operation: "seeing dev", reason: .sessionEnded))
        ) {
            try await world.call(.observe(dev), by: session)
        }
        #expect(try await access.approvals(after: nil, waiting: .zero).isEmpty && world.presenter.openings == asked)
    }

    // The ids of the element reads a session got, the last 8 a machine, while it lives (ADR-0142).
    @Test func aSessionKeepsItsLastEightReadsAMachine() async throws {
        let ended = Mutex<[AgentSession]>([])
        access.whenSessionEnds { session in ended.withLock { $0.append(session) } }
        let session = try await world.session()
        let (dev, other) = (VirtualMachineID(), VirtualMachineID())
        let ids = (0...AccessibilityReadLimits.kept).map { String(format: "%08x", $0) }
        for id in ids {
            await access.received(read: id, on: dev, by: session)
        }
        await access.received(read: ids[0], on: other, by: session)

        #expect(await !access.got(read: ids[0], on: dev, by: session))
        #expect(await access.got(read: ids[1], on: dev, by: session))
        #expect(await access.got(read: ids[8], on: dev, by: session))
        #expect(await access.got(read: ids[0], on: other, by: session), "each machine its own")

        world.processes.exit(500)
        try await eventually(timeout: .milliseconds(2500), every: .milliseconds(5)) { !ended.withLock { $0 }.isEmpty }
        await access.received(read: "0000000f", on: dev, by: session)

        #expect(await !access.got(read: "0000000f", on: dev, by: session), "a session that ended records nothing")
        #expect(await !access.got(read: ids[8], on: dev, by: session))
    }
}
