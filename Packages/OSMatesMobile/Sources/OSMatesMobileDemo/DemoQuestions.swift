import Foundation
import OSMatesFakeMac
import OSMatesRemoteAPI

extension FakeContents {
    // What the demo's agents ask from the start.
    static let demoQuestions = [machine, forward]

    private static let codex = Schemas.Asker(name: "Codex", identity: .init(.signed), signer: "OpenAI OpCo, LLC")
    private static let claude = Schemas.Asker(
        name: "Claude Code", identity: .init(.signed), signer: "Anthropic PBC")

    private static let ubuntu = (id: "ubuntu", name: "ubuntu-dev")

    // `title` and `summary` are the Mac's words, which the app shows only for a kind it doesn't know.
    private static func question(
        _ kind: Schemas.Question.KindPayload.Known, _ agent: Schemas.Asker, title: String = "", summary: String = "",
        machine: (id: String, name: String)? = nil, durations: [Schemas.GrantDuration.Known] = [.once],
        _ fill: (inout Schemas.Question) -> Void = { _ in }
    ) -> Schemas.Question {
        // The Mac sets the times.
        var question = Schemas.Question(
            id: kind.rawValue, kind: .init(kind), title: title, summary: summary, agent: agent,
            machineId: machine?.id, machineName: machine?.name, durations: durations.map { .init($0) },
            risk: .init(.confirm), askedAt: .distantPast, expiresAt: .distantPast)
        fill(&question)
        return question
    }

    static let machine = question(
        .machine, codex, machine: ("windows", "Windows 11"), durations: [.always, .session]
    ) {
        $0.risk = .init(.ordinary)
        $0.quickAllow = .init(.session)
        $0.machine = .init(shares: [])
    }

    static let sharingMachine = question(.machine, claude, machine: ubuntu, durations: [.always, .session]) {
        $0.id = "sharingMachine"
        $0.machine = .init(shares: [
            .init(folder: "/Users/alex/Projects", isReadOnly: false),
            .init(folder: "/Users/alex/Fonts", isReadOnly: true),
        ])
    }

    static let newMachines = question(.newMachines, claude, durations: [.always, .session])

    static let folder = question(.folder, claude, durations: [.always, .once]) {
        $0.folder = .init(path: "/Users/alex/Projects/website", access: .init(.from))
    }

    static let file = question(.file, codex) {
        $0.file = .init(path: "/Users/alex/Downloads/debian.iso", access: .init(.from))
    }

    static let forward = question(.forward, claude, machine: ubuntu) {
        $0.forward = .init(forwards: [
            .init(transport: "tcp", macPort: 8080, guestAddress: "localhost", guestPort: 3000)
        ])
    }

    static let destination = question(.destination, codex, machine: ubuntu) {
        $0.destination = .init(
            rule: "tcp registry.npmjs.org:443", reason: "To install the packages of the project")
    }

    static let usb = question(.usb, codex, machine: ubuntu) {
        $0.usb = .init(name: "Pixel 11", vendorId: 0x18D1, productId: 0x4EE7)
    }

    static let deleteMachine = question(.deleteMachine, claude, machine: ("server", "staging-db")) {
        $0.deleteMachine = .init(snapshotCount: 3)
    }

    // As a Mac newer than this app asks it.
    static let laterKind = question(
        .machine, codex, title: "Let “Codex” use the camera?",
        summary: "“ubuntu-dev” gets the picture of the Mac’s camera.", machine: ubuntu
    ) {
        $0.id = "useCamera"
        $0.kind = .init(text: "useCamera")
    }
}
