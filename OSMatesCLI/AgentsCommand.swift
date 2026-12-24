import ArgumentParser
import Foundation
import OSMatesApplication
import OSMatesDomain

// The person's view of agents' clients and what they may do (ADR-0282). Questions are answered in the app.
struct AgentsCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "agents",
        abstract: "List, allow and revoke what AI agents' programs may do with machines.",
        discussion: """
            OSMates knows an agent by the program that runs `osmates mcp` or `osmates agent`, from its signature. A \
            new one asks you before it makes a machine, uses one it did not make, copies from or into a folder of this \
            Mac, forwards a port, reaches a blocked destination, attaches a USB device or deletes your machine. Allow \
            here what a run nobody watches needs.
            """,
        subcommands: [List.self, Allow.self, Revoke.self],
        defaultSubcommand: List.self)

    struct List: AsyncParsableCommand, JSONCommand {
        // Named, so that --experimental-dump-help gives it as the default subcommand.
        static let configuration = CommandConfiguration(
            commandName: "list",
            abstract: "List the agents' programs OSMates has seen, what you allowed them and the questions open now.")

        @OptionGroup var output: OutputOptions<AgentPermissions>

        func run() async throws {
            let permissions = try await makeService().permissions()
            if output.json {
                try output.printJSON(permissions)
                return
            }
            guard !permissions.clients.isEmpty || !permissions.grants.isEmpty else {
                print("No agent has used OSMates yet.")
                return
            }
            for known in permissions.clients {
                let client = known.client
                print(client.displayName)
                print("  key: \(client.key)")
                if let signer = client.signer {
                    print("  signed by: \(signer)")
                }
                if let reported = client.reportedLine(in: .english) {
                    print("  \(reported)")
                }
                for grant in permissions.grants where grant.clientKey == client.key {
                    print("  " + describe(grant, names: permissions.machineNames))
                }
                let made = permissions.made.filter { $0.client == client.key }
                    .map { "“\(permissions.machineNames[$0.machine] ?? $0.machine.description)”" }
                if !made.isEmpty {
                    print("  Use \(made.joined(separator: ", ")), which it made")
                }
            }
            for question in permissions.questions {
                print("Open question: \(question.title(in: .english))")
            }
        }

        private func describe(_ grant: PermissionGrant, names: [VirtualMachineID: String]) -> String {
            let length =
                switch grant.duration {
                case .once, .session: "for its session"
                case .day: "until \(grant.expiresAt?.formatted(.iso8601) ?? "")"
                case .always: "always"
                }
            return grant.title(machineName: grant.target.machine.flatMap { names[$0] }, in: .english) + ", \(length)"
        }
    }

    // What `allow` gives and `revoke` takes, as a question asks it.
    struct Target: ParsableArguments {
        @Flag(help: "Make machines, clone and run throwaway ones, and use what it makes.")
        var newMachines = false

        @Option(help: "Use this machine, or with an option below, only that on it.")
        var vm: String?

        @Option(help: "Copy files from this folder of the Mac and those in it into its machines.")
        var copyFrom: String?

        @Option(help: "Copy files from its machines into this folder of the Mac and those in it.")
        var copyInto: String?

        @Option(help: "Forward this port of the Mac to the machine, as 8080:80.")
        var forward: String?

        @Option(help: "Connect the machine to this destination, as example.com or tcp host:8080.")
        var destination: String?

        @Option(help: "Attach the USB device with this vendor and product, as 046d:c52b.")
        var usb: String?

        @Option(help: "The USB device's serial number.")
        var serial: String?

        @Flag(help: "Delete the machine.")
        var delete = false

        private var onMachine: Int {
            [forward != nil, destination != nil, usb != nil, delete].count { $0 }
        }

        var isGiven: Bool {
            newMachines || vm != nil || copyFrom != nil || copyInto != nil || onMachine > 0
        }

        var isMachine: Bool { vm != nil && onMachine == 0 }

        func validate() throws {
            guard [newMachines, vm != nil, copyFrom != nil, copyInto != nil].count(where: { $0 }) <= 1, onMachine <= 1
            else { throw ValidationError("Name one thing; run the command again for the next.") }
            guard vm != nil || onMachine == 0 else {
                throw ValidationError("--forward, --destination, --usb and --delete go with --vm.")
            }
            guard serial == nil || usb != nil else { throw ValidationError("--serial goes with --usb.") }
        }

        func target(_ service: any VirtualMachineService) async throws -> PermissionTarget? {
            if newMachines { return .newMachines }
            if let copyFrom { return .folder(path: VirtualMachineCommand.Copy.absolute(copyFrom), access: .from) }
            if let copyInto { return .folder(path: VirtualMachineCommand.Copy.absolute(copyInto), access: .into) }
            guard let vm else { return nil }
            let machine = try await service.info(of: vm, includingSpace: false).status.id
            if let forward { return .forward(machine, try PortForward(parsing: forward)) }
            if let destination { return .destination(machine, try EgressRule(destination)) }
            if let usb { return .usb(machine, try USBDeviceSelector(usb, serial: serial)) }
            return delete ? .deletion(machine) : .machine(machine)
        }
    }

    struct Allow: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Allow an agent's program ahead what it would ask you.",
            discussion: """
                Name the program by the path of its executable, which allows the build there now, even before its \
                first call, or by a key or a name that `osmates agents list` shows; a name several builds share is \
                refused. A program signed by a developer may be allowed always; others for 24 hours at most. \
                `guest` names the programs in the machine --vm names, which run `osmates-agent host` there: they may \
                only be allowed its snapshots, reverts and restarts. A program called guest is named by its key or \
                its path.
                """)

        @Argument(help: "The program's executable path, name or key.")
        var client: String

        @OptionGroup var target: Target

        @Flag(help: "With --vm alone: look at the machine and change nothing, also one the program made.")
        var viewOnly = false

        @Option(name: .customLong("for"), help: "24h or always.")
        var duration: String

        func validate() throws {
            guard target.isGiven else {
                throw ValidationError("Give --vm <machine>, --new-machines, --copy-from or --copy-into <folder>.")
            }
            guard !viewOnly || target.isMachine else { throw ValidationError("--view-only goes with --vm alone.") }
            guard GrantDuration(rawValue: duration) == .day || GrantDuration(rawValue: duration) == .always else {
                throw ValidationError("--for takes 24h or always.")
            }
            if client == GuestClient.name, !target.isMachine || viewOnly {
                throw ValidationError("Programs in a machine are allowed on the machine --vm names.")
            }
        }

        func run() async throws {
            let service = makeService()
            guard let asked = try await target.target(service) else { return }
            let grant = try await service.grant(
                GrantRequest(
                    client: absoluteIfPath(client), target: asked, viewOnly: viewOnly,
                    duration: GrantDuration(rawValue: duration) ?? .day))
            print(
                "Allowed: \(grant.title(machineName: target.vm, in: .english))"
                    + (grant.expiresAt.map { ", until \($0.formatted(.iso8601))" } ?? "") + ".")
            if !grant.shares.isEmpty {
                let folders = grant.shares.map { $0.folder.path(percentEncoded: false) }.joined(separator: ", ")
                print("It reaches the folders of this Mac the machine shares: \(folders).")
            }
        }
    }

    struct Revoke: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Take back what an agent's program may do, at its next call.",
            discussion: """
                Without an option it takes everything back. --vm alone also takes a machine the program made. A name \
                or a path takes it from every build of the program OSMates has seen under it. `guest` takes it from \
                the programs in the machine --vm names, or in every machine.
                """)

        @Argument(help: "The program's executable path, name or key.")
        var client: String

        @OptionGroup var target: Target

        func run() async throws {
            let service = makeService()
            let asked = try await target.target(service)
            let count = try await service.revoke(RevokeRequest(client: absoluteIfPath(client), target: asked))
            print(count == 0 && !target.isMachine ? "Nothing to revoke." : "Revoked.")
        }
    }
}

// Keys hold slashes too, so only a file that exists here is taken as a path.
private func absoluteIfPath(_ reference: String) -> String {
    guard reference.contains("/") else { return reference }
    let path = VirtualMachineCommand.Copy.absolute(reference)
    return FileManager.default.fileExists(atPath: path) ? path : reference
}
