import ArgumentParser
import Darwin
import Foundation
import OSMatesApplication
import OSMatesDomain
import OSMatesMacClient
import OSMatesMobileApplication
import OSMatesMobileDomain
import OSMatesPlatform
import OSMatesXPC

// Local's tokens (ADR-0150), This Network's paired devices (ADR-0263) and the Macs this one reaches (ADR-0279), the
// browser at the tailnet name (ADR-0174) and cloud clients at its Funnel name (ADR-0194).
struct RemoteCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "remote",
        abstract:
            "Serve the MCP tools over HTTP on this Mac, pair it with your other devices, and reach it from a browser.",
        discussion: """
            With Local on, OSMates serves MCP over Streamable HTTP at \(LocalListener.url), on this Mac's loopback \
            only. Each request needs a token you made, as `Authorization: Bearer <token>`, and its session is held \
            to the token's profile.

            With This Network on, your other Macs, iPhones and iPads pair with this Mac on port \
            \(NetworkListener.port) and see its machines. An agent on a Mac drives them with `osmates mcp --mac`.

            With the tailnet browser on, a browser in your Tailscale tailnet opens this Mac on port \
            \(TailnetListener.port) and signs in with a passkey. With Cloud Clients on, a cloud MCP client reaches \
            this Mac through your Tailscale Funnel on port \(CloudListener.funnelPort).

            All four are off until you turn them on.

            MCP over HTTP and tokens: https://osmates.com/docs/mcp-http

            Examples:
            $ osmates remote set local on
            $ osmates remote token create my-script --profile operator
            """,
        subcommands: [
            Status.self, Change.self, Tokens.self, Token.self, Connections.self, Devices.self, Pair.self, Unpair.self,
            Key.self, PasskeyCommand.self, Clients.self,
        ],
        defaultSubcommand: Status.self)

    struct Status: AsyncParsableCommand, JSONCommand {
        static let configuration = CommandConfiguration(
            commandName: "status",
            abstract:
                "Say whether Local and This Network are on, where clients connect, the paired devices and this Mac's key."
        )

        @OptionGroup var output: OutputOptions<RemoteStatus>

        func run() async throws {
            let status = try await makeService().remoteStatus()
            if output.json {
                try output.printJSON(status)
                return
            }
            print(RemoteCommand.describe(status))
        }
    }

    struct Change: AsyncParsableCommand, JSONCommand {
        static let configuration = CommandConfiguration(
            commandName: "set",
            abstract: "Turn MCP over HTTP on this Mac, This Network, the tailnet browser or Cloud Clients on or off.",
            discussion: """
                `set local on` listens on port \(LocalListener.port) of \(LocalListener.host) and \
                \(LocalListener.ipv6Host) alone, out of reach of machines and other computers. `set network on` \
                listens on port \(NetworkListener.port) of every interface for your paired devices alone, and announces \
                this Mac as \(NetworkListener.serviceType). Machines are shut out before any TLS.

                `set tailnet on` serves HTTPS on port \(TailnetListener.port) of this Mac's tailnet addresses, with a \
                certificate Tailscale issues; the tailnet must issue HTTPS certificates. `set cloud-clients on` needs \
                the tailnet browser and Funnel in the tailnet's policy. It adds a funnel from port \
                \(CloudListener.funnelPort) to \(CloudListener.host):\(CloudListener.port), unless that port serves \
                something else.

                off closes the part and ends its sessions. `set tailnet off` also signs every browser out and turns \
                Cloud Clients off.

                Remote access: https://osmates.com/docs/remote

                Examples:
                $ osmates remote set local on
                $ osmates remote set tailnet off
                """)

        @Argument(help: "What to turn on or off: local, network, tailnet or cloud-clients.")
        var part: Part

        @Argument(help: "on or off.")
        var state: Switch

        @OptionGroup var output: OutputOptions<RemoteStatus>

        enum Part: String, ExpressibleByArgument, CaseIterable {
            case local
            case network
            case tailnet
            case cloudClients = "cloud-clients"
        }

        enum Switch: String, ExpressibleByArgument, CaseIterable {
            case on
            case off
        }

        func run() async throws {
            let on = state == .on
            let change =
                switch part {
                case .local: RemoteSettingsChange(local: on)
                case .network: RemoteSettingsChange(network: on)
                case .tailnet: RemoteSettingsChange(tailnet: on)
                case .cloudClients: RemoteSettingsChange(cloudClients: on)
                }
            let status = try await makeService().changeRemoteSettings(change)
            if output.json {
                try output.printJSON(status)
                return
            }
            print(RemoteCommand.describe(status))
        }
    }

    struct Tokens: AsyncParsableCommand, JSONCommand {
        static let configuration = CommandConfiguration(
            commandName: "tokens", abstract: "List the tokens you made, never their secrets.")

        @OptionGroup var output: OutputOptions<[RemoteToken]>

        func run() async throws {
            let tokens = try await makeService().remoteTokens()
            if output.json {
                try output.printJSON(tokens)
                return
            }
            guard !tokens.isEmpty else {
                print("No token yet. Make one with `osmates remote token create <name>`.")
                return
            }
            for token in tokens {
                print(RemoteCommand.describe(token))
            }
        }
    }

    struct Token: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "token", abstract: "Make or revoke a token for an MCP client.",
            subcommands: [Create.self, Revoke.self])

        struct Create: AsyncParsableCommand, JSONCommand {
            static let configuration = CommandConfiguration(
                abstract: "Make a token for an MCP client on this Mac, and print it once.",
                discussion: """
                    The token is shown this once: OSMates keeps only its SHA-256. Give it to the client as \
                    `Authorization: Bearer <token>`. Its sessions list and may use the tools of --profile, and the \
                    client asks you before it uses a machine, as `osmates mcp`'s clients do. A token works on this \
                    Mac only.
                    """)

            @Argument(help: "A name you know the client by, shown when it asks and in the trail.")
            var name: String

            @Option(help: "The tools its sessions may list and call: read-only, operator or full.")
            var profile = ProfileArgument(.operator)

            @Option(help: "Days until it expires, 1 to 365; without it, it lasts until revoked.")
            var days: Int?

            @OptionGroup var output: OutputOptions<RemoteTokenCreated>

            func run() async throws {
                let created = try await makeService().createRemoteToken(
                    RemoteTokenRequest(name: name, profile: profile.profile, days: days))
                if output.json {
                    try output.printJSON(created)
                    return
                }
                print(created.secret)
                printError(
                    "Token “\(created.token.name)” (\(created.token.id)) for \(LocalListener.url). It is shown only "
                        + "now; OSMates can't show it again.")
            }
        }

        struct Revoke: AsyncParsableCommand {
            static let configuration = CommandConfiguration(
                abstract: "Revoke a token; its clients' sessions end at once, with their leases.")

            @Argument(help: "The token's name or id.")
            var token: String

            func run() async throws {
                try await makeService().revokeRemoteToken(token)
                print("Revoked \(token).")
            }
        }
    }

    struct Connections: AsyncParsableCommand, JSONCommand {
        static let configuration = CommandConfiguration(
            commandName: "connections",
            abstract: "List the sessions of MCP clients over HTTP and of agents on paired Macs.")

        @OptionGroup var output: OutputOptions<[RemoteConnection]>

        func run() async throws {
            let connections = try await makeService().remoteConnections()
            if output.json {
                try output.printJSON(connections)
                return
            }
            guard !connections.isEmpty else {
                print("No client is connected.")
                return
            }
            for connection in connections {
                let reported = connection.reportedName.map { ", says it is \(GuestText.quoted($0))" } ?? ""
                let waiting = connection.attached ? "" : ", waiting for osmates-remoted"
                let client = connection.token == nil ? connection.client : "token “\(connection.client)”"
                print(
                    "\(connection.session): \(client), \(connection.era.rawValue) MCP, from "
                        + "\(connection.address)\(reported), since \(connection.startedAt.formatted(.iso8601))"
                        + waiting)
            }
        }
    }

    static func describe(_ status: RemoteStatus) -> String {
        var lines: [String] = []
        if status.settings.local {
            let tokens = status.tokens == 1 ? "1 token" : "\(status.tokens) tokens"
            let connections = status.connections == 1 ? "1 session" : "\(status.connections) sessions"
            let helper = status.helperRunning ? "" : " osmates-remoted isn't running yet."
            lines.append("Local is on at \(status.url), with \(tokens) and \(connections).\(helper)")
        } else {
            lines.append("Local is off. Turn it on with `osmates remote set local on`.")
        }
        if status.settings.network {
            let state =
                status.networkProblem.map { "can't listen: \($0)" }
                ?? (status.networkListening
                    ? "listens on port \(NetworkListener.port)" : "starts on port \(NetworkListener.port)")
            lines.append(
                "This Network is on and \(state), with \(count(status.pairedDevices, "device")) that may connect here.")
            if status.localNetworkDenied {
                lines.append(
                    "Your other Macs don't list this one: OSMates can't use the local network. Turn on OSMates in "
                        + "System Settings > Privacy & Security > Local Network.")
            }
        } else {
            lines.append("This Network is off. Turn it on with `osmates remote set network on`.")
        }
        // A Mac that only connects out needs its key too.
        if let key = status.deviceKey {
            if !status.settings.network {
                lines.append("Connections to your other Macs fail: \(key.reason).")
            }
            lines.append(Key.next(key))
        }
        if status.reachedMacs > 0 {
            lines.append("This Mac reaches \(count(status.reachedMacs, "paired Mac")).")
        }
        if status.settings.tailnet {
            let passkeys = count(status.passkeys, "passkey")
            switch status.tailnet {
            case .serving:
                lines.append("The tailnet browser is on at \(status.tailnet.url ?? ""), with \(passkeys).")
            case .failed(let problem):
                lines.append("The tailnet browser is on but doesn't serve: \(problem.reason).")
            case .off, .starting:
                lines.append("The tailnet browser is on and starts at this Mac's tailnet name.")
            }
        } else {
            lines.append("The tailnet browser is off. Turn it on with `osmates remote set tailnet on`.")
        }
        if status.settings.cloudClients {
            let grants = count(status.cloudGrants, "client")
            switch status.cloud {
            case .serving:
                lines.append("Cloud Clients are on at \(status.cloud.url ?? ""), with \(grants) allowed.")
            case .failed(let problem):
                lines.append("Cloud Clients are on but don't serve: \(problem.reason).")
            case .off, .starting:
                lines.append("Cloud Clients are on and start at this Mac's Funnel name.")
            }
        } else {
            lines.append("Cloud Clients are off. Turn them on with `osmates remote set cloud-clients on`.")
        }
        if let fingerprint = status.fingerprint {
            lines.append("This Mac's key: \(fingerprint.short) (\(fingerprint.hex)).")
        }
        return lines.joined(separator: "\n")
    }

    static func count(_ number: Int, _ noun: String) -> String {
        number == 1 ? "1 \(noun)" : "\(number) \(noun)s"
    }

    struct Devices: AsyncParsableCommand, JSONCommand {
        static let configuration = CommandConfiguration(
            commandName: "devices",
            abstract:
                "List the devices and passkeys that may connect to this Mac and the Macs this one reaches, with their keys."
        )

        @OptionGroup var output: OutputOptions<RemoteDevices>

        func run() async throws {
            let devices = try await makeService().remoteDevices()
            if output.json {
                try output.printJSON(devices)
                return
            }
            if let fingerprint = devices.thisMac {
                print("This Mac's key: \(fingerprint.short)")
            }
            guard !devices.paired.isEmpty || !devices.reached.isEmpty || !devices.passkeys.isEmpty else {
                print("No device or passkey is paired yet. Pair one with `osmates remote pair`.")
                return
            }
            for passkey in devices.passkeys {
                let seen = passkey.lastSeenAt.map { ", last signed in \($0.formatted(.iso8601))" } ?? ""
                let push = passkey.notifications == 0 ? "" : ", \(count(passkey.notifications, "browser")) notified"
                print("\(passkey.name) (\(passkey.id)): a passkey at \(passkey.site)\(seen)\(push)")
            }
            for device in devices.paired {
                let seen = device.lastSeenAt.map { ", last seen \($0.formatted(.iso8601))" } ?? ""
                print(
                    "\(device.name) (\(device.id)): \(RemoteCommand.kind(device.kind)), may connect here, key "
                        + "\(device.fingerprint.short)\(seen)")
            }
            for mac in devices.reached {
                print(
                    "\(mac.name) (\(mac.id)): this Mac reaches it at \(mac.address), key \(mac.fingerprint.short)")
            }
        }
    }

    static func kind(_ kind: PairedDevice.Kind) -> String {
        switch kind {
        case .iPhone: "iPhone"
        case .iPad: "iPad"
        case .appleWatch: "Apple Watch"
        case .mac: "Mac"
        }
    }

    struct Pair: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "pair", abstract: "Pair this Mac with another Mac, an iPhone or an iPad of yours.",
            discussion: """
                Without --to, this Mac waits 5 minutes for a device that wants to use it. You allow it in OSMates on \
                this Mac, which opens to ask. With --to, this Mac asks to use that one, which must wait for it, by \
                this command or by Pair a Mac in Settings > Remote, and you answer here, on a terminal. Either way \
                both screens show the same 6 digits, and you compare them.
                """)

        @Option(help: "The other Mac: a name or an address on your network or VPN, with :port when not 7331.")
        var to: String?

        func run() async throws {
            if let to {
                guard isatty(STDIN_FILENO) != 0 else {
                    throw ValidationError("Pairing with --to asks you to compare a number, which needs a terminal.")
                }
                try await ask(to)
            } else {
                try await wait()
            }
        }

        private func wait() async throws {
            let service = makeService()
            var status = try await service.openDeviceWindow(.compare)
            guard let window = status.window else { throw Self.ended("No device was paired.") }
            let signals = onFirstSignal(of: [SIGINT, SIGTERM]) { number in
                Task {
                    try? await service.closeDeviceWindow()
                    OSMatesCommand.end(by: number)
                }
            }
            defer { for signal in signals { signal.cancel() } }
            // A device that pairs anew keeps its ID, and a Watch comes with its iPhone.
            let before = Dictionary(uniqueKeysWithValues: status.devices.map { ($0.id, $0.pairedAt) })
            printNow(
                """
                This Mac waits until \(Wording.english.time(window.expiresAt)). On another Mac, choose Connect to a \
                Mac in Settings > Remote, or run `osmates remote pair --to <address>`. On an iPhone or iPad, choose \
                Add a Mac, then Enter Address Instead. This Mac's addresses:
                """)
            for address in window.addresses { printNow("  \(address.text)") }
            var asked: PairedDevicesStatus.Question?
            while true {
                if let added = status.devices.first(where: { $0.owner == nil && before[$0.id] != $0.pairedAt }) {
                    printNow("Paired with \(added.name). It can use this Mac now.")
                    return
                }
                if let question = status.question, let digits = question.digits {
                    if question.id != asked?.id {
                        let kind = RemoteCommand.kind(question.kind)
                        printNow(
                            """
                            \(GuestText.quoted(question.name)) (\(kind), \(question.address)) asks to use this Mac. \
                            It must show \(digits). Compare them, then allow it in OSMates on this Mac.
                            """)
                    }
                    asked = question
                } else if let asked {
                    try await service.closeDeviceWindow()
                    let name = GuestText.quoted(asked.name)
                    throw Self.ended(
                        Date.now < asked.expiresAt
                            ? "\(name) wasn't paired: it was not allowed, or it stopped asking."
                            : "\(name) wasn't paired: nobody allowed it in time.")
                } else if status.window == nil {
                    throw Self.ended("No device was paired: none asked in time.")
                }
                status = try await service.pairedDevicesStatus(after: status.sequence, waiting: .seconds(30))
            }
        }

        private static func ended(_ reason: String) -> ExitCode {
            printError(reason)
            return .failure
        }

        private static func agrees(_ question: String) -> Bool {
            print("\(question) [y/N] ", terminator: "")
            return readLine()?.lowercased().hasPrefix("y") == true
        }

        private func ask(_ address: String) async throws {
            let service = makeService()
            let pairing = RelayedPairing(macs: service) { LineSocket($0, limit: $1) }
            do throws(PairingFailure) {
                let conversation = try await pairing.ask(address)
                defer { conversation.close() }
                guard Self.agrees("Do both Macs show \(conversation.digits)?") else {
                    await conversation.cancel()
                    throw .otherDigits
                }
                print("Now allow this Mac on the other one.")
                guard let mac = KnownMac(try await conversation.allowed()) else { throw .notSaved }
                do { try await service.addKnownMac(mac) } catch { throw .notSaved }
                print(
                    "Paired with \(mac.name) (\(mac.id)). Its machines show in OSMates' library, and `osmates mcp "
                        + "--mac \(GuestText.quoted(mac.name))` drives them.")
            } catch {
                printError("Can't pair with \(address): \(error.reason(address)).")
                throw ExitCode.failure
            }
        }
    }

    struct Unpair: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "unpair",
            abstract:
                "Unpair a Mac, iPhone or iPad, or remove a passkey, by its name or id in `osmates remote devices`.",
            discussion: """
                A device that may connect here loses its connections and its agents' sessions here at once, with \
                their hold on machines, and what you allowed its agents. A Mac this one reaches goes from Remote \
                Macs. A name removes both when two Macs use each other. A passkey's browsers are signed out and get \
                no more notifications.
                """)

        @Argument(help: "The device's or the passkey's name or id.")
        var device: String

        func run() async throws {
            let device = try await makeService().unpairDevice(device)
            print("Unpaired \(device.name) (\(device.id)).")
        }
    }

    // This Mac's device key, which the keychain may refuse a build whose signature differs from the one it allows.
    struct Key: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "key", abstract: "Allow this Mac's device key again, or make a new one.",
            discussion: """
                After an update or a build from source, the login keychain can ask before OSMates uses this Mac's \
                device key, and This Network stops and connections to your other Macs fail until you answer. \
                `key allow` shows the keychain's dialog on this Mac's screen: choose Always Allow, and the key and \
                every pairing stay as they are. `key new` makes a new key when the old one is gone or refused: every \
                paired device then pairs again.
                """,
            subcommands: [Allow.self, New.self])

        static func next(_ problem: DeviceKeyProblem) -> String {
            switch problem {
            case .needsPermission:
                "Run `osmates remote key allow` and choose Always Allow in the keychain's dialog on this Mac's screen."
            case .denied:
                "Run `osmates remote key allow` to be asked again, or `osmates remote key new` for a new key, which "
                    + "every paired device pairs with again."
            case .missing, .unreadable:
                "Run `osmates remote key new` for a new key, which every paired device pairs with again."
            }
        }

        struct Allow: AsyncParsableCommand, JSONCommand {
            static let configuration = CommandConfiguration(
                abstract: "Show the keychain's dialog for this Mac's device key, and listen again once you allow it.")

            @OptionGroup var output: OutputOptions<RemoteStatus>

            func run() async throws {
                if !output.json {
                    printError(
                        "Answer the keychain's dialog on this Mac's screen; Always Allow keeps it from asking again.")
                }
                let status = try await makeService().allowDeviceKey()
                if output.json {
                    try output.printJSON(status)
                    return
                }
                print(RemoteCommand.describe(status))
            }
        }

        struct New: AsyncParsableCommand, JSONCommand {
            static let configuration = CommandConfiguration(
                abstract: "Make a new device key for this Mac; every paired device pairs again.",
                discussion: """
                    The devices that may connect here and the Macs this one reaches pin the old key, so each pairing goes \
                    with it, and their sessions here end with their hold on machines. Without --yes, it asks first.
                    """)

            @Flag(help: "Do not ask first.")
            var yes = false

            @OptionGroup var output: OutputOptions<DeviceKeyRenewal>

            func run() async throws {
                // JSON output carries only the result (ADR-0130), so it never asks.
                if !yes, output.json {
                    throw ValidationError(
                        "Pass --yes with --json: a new key unpairs every device, and --json asks nothing.")
                }
                let service = makeService()
                if !yes {
                    let devices = try await service.remoteDevices()
                    let paired = devices.paired.count + devices.reached.count
                    guard isatty(STDIN_FILENO) != 0 else {
                        throw ValidationError("Pass --yes to make a new key without a terminal to ask on.")
                    }
                    print(
                        "A new key unpairs \(count(paired, "device")), and each pairs with this one again. Make it? [y/N] ",
                        terminator: "")
                    guard readLine()?.lowercased().hasPrefix("y") == true else {
                        print("Nothing changed.")
                        return
                    }
                }
                let renewal = try await service.renewDeviceKey()
                if output.json {
                    try output.printJSON(renewal)
                    return
                }
                for device in renewal.dropped {
                    print("Unpaired \(device.name) (\(device.id)).")
                }
                print(RemoteCommand.describe(renewal.status))
            }
        }
    }

    // A link that adds a passkey, for a phone or a computer in your tailnet (ADR-0174).
    struct PasskeyCommand: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "passkey", abstract: "Add a passkey for a browser in your tailnet.",
            subcommands: [Add.self])

        struct Add: AsyncParsableCommand, JSONCommand {
            static let configuration = CommandConfiguration(
                abstract: "Print a link that adds a passkey; open it on the phone or computer within 10 minutes.",
                discussion: """
                    The tailnet browser must be on and serving. The link works once. Open it in Safari or another \
                    current browser on a device in your tailnet, name the passkey and confirm with Face ID, Touch ID \
                    or the device's code. The passkey belongs to this Mac's tailnet name: a new name needs new \
                    passkeys. `osmates remote unpair <name>` removes one.
                    """)

            @OptionGroup var output: OutputOptions<PasskeyInvite>

            func run() async throws {
                let invite = try await makeService().invitePasskey()
                if output.json {
                    try output.printJSON(invite)
                    return
                }
                print(invite.link)
                print("Open it on the device by \(Wording.english.time(invite.expiresAt)).")
            }
        }
    }

    // The cloud clients the person allowed: list and revoke (ADR-0194).
    struct Clients: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "clients", abstract: "List the cloud clients you allowed, or revoke one.",
            discussion: """
                A cloud client is one you added as a connector with this Mac's Funnel URL, then allowed after \
                signing in with a passkey on the tailnet page and again on this Mac. Each has the profile you chose. \
                Revoking one ends its sessions with their hold on machines, and its tokens stop working at once.
                """,
            subcommands: [List.self, Revoke.self], defaultSubcommand: List.self)

        struct List: AsyncParsableCommand, JSONCommand {
            static let configuration = CommandConfiguration(
                commandName: "list", abstract: "List the cloud clients you allowed, never their tokens.")

            @OptionGroup var output: OutputOptions<[CloudGrant]>

            func run() async throws {
                let grants = try await makeService().cloudGrants()
                if output.json {
                    try output.printJSON(grants)
                    return
                }
                guard !grants.isEmpty else {
                    print("No cloud client is allowed. Add OSMates as a connector in the client first.")
                    return
                }
                for grant in grants {
                    print(RemoteCommand.describe(grant))
                }
            }
        }

        struct Revoke: AsyncParsableCommand, JSONCommand {
            static let configuration = CommandConfiguration(
                abstract: "Revoke a cloud client; its sessions end at once, with their hold on machines.",
                discussion: "With --json it prints the cloud clients still allowed.")

            @Argument(help: "The client's id, as `osmates remote clients` lists it.")
            var client: String

            @OptionGroup var output: OutputOptions<[CloudGrant]>

            func run() async throws {
                guard let id = CloudGrantID(client) else {
                    throw ValidationError("A cloud client's id is grant- and 12 hexadecimal digits.")
                }
                let service = makeService()
                try await service.revokeCloudGrant(id)
                if output.json {
                    try output.printJSON(try await service.cloudGrants())
                    return
                }
                print("Revoked \(id).")
            }
        }
    }

    static func describe(_ grant: CloudGrant) -> String {
        let used = grant.lastUsedAt.map { ", last used \($0.formatted(.iso8601))" } ?? ""
        return "\(grant.client.shownName) (\(grant.id)): \(grant.profile.rawValue), allowed with "
            + "\(GuestText.quoted(grant.approvedWith)) on \(grant.createdAt.formatted(.iso8601))\(used)"
    }

    static func describe(_ token: RemoteToken) -> String {
        let expires = token.expiresAt.map { "expires \($0.formatted(.iso8601))" } ?? "lasts until revoked"
        let used = token.lastUsedAt.map { ", last used \($0.formatted(.iso8601))" } ?? ""
        return "\(token.name) (\(token.id)): \(token.profile.rawValue), \(expires)\(used)"
    }
}
