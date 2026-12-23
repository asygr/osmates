import Foundation
import OSMatesFakeMac
import OSMatesRemoteAPI

// The words are the Mac's.
extension FakeContents {
    // What the demo's agents ask from the start.
    static let demoQuestions = [useMachine, forwardPort]

    private static let codex = Schemas.Asker(name: "Codex", identity: .init(.signed), signer: "OpenAI OpCo, LLC")
    private static let claude = Schemas.Asker(
        name: "Claude Code", identity: .init(.signed), signer: "Anthropic PBC")

    private static let durations: [Schemas.DurationOffer] = [
        .init(duration: .init(.session), title: "This session"), .init(duration: .init(._24h), title: "24 hours"),
        .init(duration: .init(.always), title: "Always"),
    ]

    private static func question(
        _ kind: Schemas.Question.KindPayload.Known, _ agent: Schemas.Asker, _ title: String, _ summary: String,
        machine: (id: String, name: String)? = nil, _ fill: (inout Schemas.Question) -> Void
    ) -> Schemas.Question {
        // The Mac sets the times.
        var question = Schemas.Question(
            id: kind.rawValue, kind: .init(kind), title: title, summary: [.init(text: summary)], agent: agent,
            machineId: machine?.id, machineName: machine?.name, risk: .init(.confirm), askedAt: .distantPast,
            expiresAt: .distantPast)
        fill(&question)
        return question
    }

    static let useMachine = question(
        .useMachine, codex, "Allow “Codex” to use “Windows 11”?",
        "Codex can see and control “Windows 11” and run commands as you.", machine: ("windows", "Windows 11")
    ) {
        $0.durations = durations
        $0.risk = .init(.ordinary)
        $0.quickAllow = .init(
            isAllowed: true, scopes: [.init(.observe), .init(.input), .init(.execUser)], duration: .init(.session))
        $0.useMachine = .init(
            needed: [
                .init(scope: .init(.observe), title: "See its screen, state and logs"),
                .init(scope: .init(.input), title: "Type and click"),
                .init(scope: .init(.execUser), title: "Run commands"),
            ],
            offered: [
                .init(scope: .init(.guestFiles), title: "Read and write its files"),
                .init(scope: .init(.execAdmin), title: "Run commands as an administrator"),
            ])
    }

    static let forwardPort = question(
        .forwardPorts, claude, "Allow “Claude Code” to open a port to “ubuntu-dev”?",
        "Programs on the Mac can reach port 3000 of “ubuntu-dev” at port 8080.", machine: ("ubuntu", "ubuntu-dev")
    ) {
        $0.durations = Array(durations.prefix(2))
        $0.forwardPorts = .init(forwards: [.init(transport: "TCP", macPort: 8080, guestPort: 3000)])
    }

    static let createMachines = question(
        .createMachines, claude, "Allow “Claude Code” to create machines?",
        "Claude Code can create machines on the Mac and use the ones it created."
    ) {
        $0.durations = durations
        $0.createMachines = .init(
            needed: [
                .init(scope: .init(.lifecycle), title: "Start, stop and delete its machines"),
                .init(scope: .init(.execAdmin), title: "Run commands as an administrator"),
            ], offered: [], administrator: "admin",
            shares: [.init(folder: "/Users/alex/Projects", isReadOnly: true)])
    }

    static let useAgain = question(
        .useAgain, codex, "Allow “Codex” to go on where it stopped?",
        "Codex gets back what you allowed it before: the screen and the files of “ubuntu-dev”.",
        machine: ("ubuntu", "ubuntu-dev")
    ) {
        $0.durations = Array(durations.prefix(1))
        $0.useAgain = .init(restores: [
            .init(
                machineName: "ubuntu-dev",
                scopes: [
                    .init(scope: .init(.observe), title: "See its screen, state and logs"),
                    .init(scope: .init(.guestFiles), title: "Read and write its files"),
                ],
                shares: [.init(folder: "/Users/alex/Projects/website", isReadOnly: false)],
                duration: .init(duration: .init(.session), title: "This session"))
        ])
    }

    static let copyFile = question(
        .copyFile, claude, "Allow “Claude Code” to copy a file to “ubuntu-dev”?",
        "Copy /Users/alex/Projects/website/.env to /home/alex/website/.env in “ubuntu-dev”.",
        machine: ("ubuntu", "ubuntu-dev")
    ) {
        $0.durations = durations
        $0.copyFile = .init(
            direction: .init(.toMachine), macPath: "/Users/alex/Projects/website/.env",
            guestPath: "/home/alex/website/.env", folder: "/Users/alex/Projects/website")
    }

    static let readFile = question(
        .readFile, codex, "Allow “Codex” to read a file on the Mac?",
        "Read /Users/alex/Downloads/debian.iso to create a machine from it."
    ) {
        $0.readFile = .init(
            path: "/Users/alex/Downloads/debian.iso", purpose: [.init(text: "To create a machine from it")])
    }

    static let deleteMachine = question(
        .deleteMachine, claude, "Allow “Claude Code” to delete “staging-db”?",
        "Delete “staging-db” and its 3 snapshots from the Mac.", machine: ("server", "staging-db")
    ) {
        $0.deleteMachine = .init(snapshotCount: 3)
    }

    static let reachAddress = question(
        .reachAddress, codex, "Allow “ubuntu-dev” to reach another address?",
        "“ubuntu-dev” can reach registry.npmjs.org.", machine: ("ubuntu", "ubuntu-dev")
    ) {
        $0.durations = durations
        $0.reachAddress = .init(
            destination: "registry.npmjs.org", transport: "TCP", ports: "443",
            reason: [.init(text: "To install the packages of the project", quotes: .init(.agent))])
    }

    // As a Mac newer than this app asks it.
    static let laterKind = question(
        .useMachine, codex, "Allow “Codex” to use the camera?", "“ubuntu-dev” gets the picture of the Mac’s camera.",
        machine: ("ubuntu", "ubuntu-dev")
    ) {
        $0.id = "useCamera"
        $0.kind = .init(text: "useCamera")
    }
}
