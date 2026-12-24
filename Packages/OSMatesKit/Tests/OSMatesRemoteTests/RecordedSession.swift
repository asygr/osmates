import Foundation
import OSMatesApplication
import OSMatesDomain
import OSMatesTesting
import Testing

// An agent's session as osmatesd records it, in memory.
struct RecordedSession: Sendable {
    let store = FakeRecordingStore()
    private let audits = FakeAuditStore()
    private let source = FakeRecordingSource()
    private let trail: AuditTrail
    private let recorder: SessionRecorder

    init() {
        trail = AuditTrail(
            store: audits, heads: FakeAuditHeads(),
            identity: AuditTrail.Identity(build: "b", version: "1", processIdentifier: 1, account: "me"))
        recorder = SessionRecorder(store: store, source: source, audit: trail)
    }

    var reader: AuditReader {
        AuditReader(store: audits, heads: FakeAuditHeads(), snapshot: { [trail] in await trail.snapshot() })
    }

    // A look at the screen, which gives this picture, and then a command.
    func record(_ picture: Data, on machine: VirtualMachineID, named name: String) async throws {
        source.add(
            RecordedMachine(
                id: machine, name: name, system: .linux, engine: .virtualization, width: 1280, height: 800,
                setting: .on))
        await trail.open()
        let shot = Screenshot(
            png: picture, width: 1280, height: 800, frame: FrameID(epoch: DisplayEpoch(rawValue: 1), number: 4))
        try await serve("screen_capture", "1", "screenshot", on: name, .screenshot(shot))
        try await serve("vm_exec", "2", "exec", on: name, .ok)
        await recorder.sessionEnded(Self.session)
    }

    private static let session = AgentSessionID.process(
        MachineOwner(processIdentifier: 500, startedAt: Date(timeIntervalSince1970: 1)))

    private func serve(_ tool: String, _ id: String, _ op: String, on name: String, _ reply: RecordedReply)
        async throws
    {
        let actor = AuditActor(
            kind: .agent, session: Self.session.description, client: "Claude Code", clientKind: "team")
        let (machine, tool) = (AuditMachine(name: name), AuditToolCall(name: tool, call: id))
        let ticket = try #require(try await trail.begin(AuditCall(op: op, machine: machine), by: actor, tool: tool))
        let seq = try #require(ticket.seq)
        await recorder.willServe(
            RecordedCall(session: Self.session, actor: actor, machine: machine, seq: seq, tool: tool, op: op))
        await recorder.served(seq, reply)
        await trail.end(ticket, .ok, detail: [:])
    }
}
