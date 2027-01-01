import Foundation

// A FreeBSD machine's seed: the NoCloud files nuageinit reads from the cidata disc at the image's first boot alone
// (nuageinit(7), ADR-0207). nuageinit reads one #cloud-config document, without MIME parts.
public struct NuageinitSeed: Hashable, Sendable {
    public var instanceID: String
    public var hostname: String
    public var user: String
    // The person's, and the machine's own, which no agent can add later (ADR-0207).
    public var authorizedKeys: [String]
    // Put before the DHCP server's, as the Linux seed's are (ADR-0015).
    public var nameservers: [IPv4Address]

    public init(
        instanceID: String, hostname: String, user: String, authorizedKeys: [String] = [],
        nameservers: [IPv4Address] = []
    ) {
        self.instanceID = instanceID
        self.hostname = hostname
        self.user = user
        self.authorizedKeys = authorizedKeys
        self.nameservers = nameservers
    }

    public var files: [String: String] {
        ["meta-data": metaData, "user-data": userData]
    }

    var metaData: String {
        YAML.render(.map([("instance-id", .string(instanceID)), ("local-hostname", .string(hostname))]))
    }

    // `users` without `default` leaves out the image's `freebsd` account and its known password. The files are written
    // before the network starts, and the account is made after it.
    var userData: String {
        var files = [Self.file(Self.leaseHookPath, Self.leaseHook)]
        if !nameservers.isEmpty {
            files.append(Self.file(Self.resolverConfigurationPath, Self.resolverConfiguration(nameservers)))
        }
        return "#cloud-config\n"
            + YAML.render(
                .map([
                    ("users", .list([.map(account)])),
                    ("ssh_pwauth", .bool(false)),
                    ("write_files", .list(files)),
                ]))
    }

    private static func file(_ path: String, _ content: String) -> YAML {
        .map([("path", .string(path)), ("content", .string(content)), ("permissions", .string("0644"))])
    }

    // `*` is no password, which sshd without PAM still lets a key sign in to, where `pw lock`'s `*LOCKED*` would not.
    // `wheel` lets the account su to root, whose password the image leaves empty.
    var account: [(String, YAML)] {
        var account: [(String, YAML)] = [
            ("name", .string(user)),
            ("shell", .string("/bin/sh")),
            ("groups", .list([.string("wheel")])),
            ("passwd", .string("*")),
        ]
        if !authorizedKeys.isEmpty {
            account.append(("ssh_authorized_keys", .list(authorizedKeys.map(YAML.string))))
        }
        return account
    }

    // FreeBSD's start-up output goes to the screen alone when there is one. dhclient-script(8) runs this after a lease,
    // so the serial console's log has the address too.
    static let leaseHookPath = "/etc/dhclient-exit-hooks"
    static let leaseHook = """
        case $reason in
        BOUND | REBOOT) echo "$interface: bound to $new_ip_address" >/dev/ttyu0 ;;
        esac

        """

    static let resolverConfigurationPath = "/etc/resolvconf.conf"

    // resolvconf(8) puts `name_servers` before the servers DHCP gives (resolvconf.conf(5)).
    static func resolverConfiguration(_ servers: [IPv4Address]) -> String {
        "name_servers=\"\(servers.map(\.description).joined(separator: " "))\"\n"
    }
}

// What a machine's cidata disc holds: cloud-init's seed, with the guest agent, or nuageinit's.
public enum MachineSeed: Hashable, Sendable {
    case cloudInit(CloudInitSeed)
    case nuageinit(NuageinitSeed)

    public var files: [String: String] {
        switch self {
        case .cloudInit(let seed): seed.files
        case .nuageinit(let seed): seed.files
        }
    }

    public var carriesGuestAgent: Bool {
        if case .cloudInit = self { true } else { false }
    }
}
