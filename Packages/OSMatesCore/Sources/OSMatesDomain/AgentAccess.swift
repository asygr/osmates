import Foundation

// The tools a session was opened with, which osmatesd holds it to whatever the person granted.
public enum AgentProfile: String, Codable, Hashable, Sendable, CaseIterable {
    // Looks without changing anything.
    case readOnly = "read-only"
    // Uses the machines there are.
    case `operator`
    // Also creates, clones, deletes and runs throwaway machines.
    case full

    public func allows(_ kind: AgentOperation.Kind) -> Bool {
        switch self {
        case .readOnly: Self.looking.contains(kind)
        case .operator: Self.looking.contains(kind) || Self.using.contains(kind)
        case .full: true
        }
    }

    private static let looking: Set<AgentOperation.Kind> = [.observe, .readFiles]
    private static let using: Set<AgentOperation.Kind> = [
        .input, .execute, .writeFiles, .snapshot, .revert, .start, .stop, .copy, .control, .cancel, .forward,
        .growDisk, .egress, .rename,
    ]
}

// A program that runs `osmates mcp` or `osmates agent`, known by its signature (ADR-0077 point 2).
public struct AgentClient: Codable, Hashable, Sendable {
    public enum Kind: String, Codable, Hashable, Sendable, CaseIterable {
        // Valid code of a team, or of Apple outside macOS itself, keyed by its designated requirement.
        case team
        case apple
        // Keyed by its code directory hash, or by its path when it has no signature.
        case adHoc = "ad-hoc"
        case unsigned
        // Nothing before launchd, or a process that changed while it was read: keyed by the session.
        case unidentified
        // The programs in one machine, which only the person allows, for that machine's snapshots alone (ADR-0131).
        case guest
        // A client of osmates-remoted, keyed by the token the person made for it (ADR-0150 point 8). A paired Mac's
        // client keeps the kind that Mac found, keyed under the Mac (ADR-0151 point 6).
        case remote

        // What a signature that names nobody can't get.
        public var longest: GrantDuration {
            switch self {
            case .team, .apple, .guest, .remote: .always
            case .adHoc, .unsigned: .day
            case .unidentified: .session
            }
        }

        public func limit(in words: Wording) -> String? {
            switch self {
            case .team, .apple, .guest, .remote: nil
            case .adHoc, .unsigned:
                words("Its signature does not say who made it, so it can be allowed for 24 hours at most.")
            case .unidentified:
                words("OSMates can’t tell which program it is, so it can be allowed for this session only.")
            }
        }
    }

    public var key: String
    public var kind: Kind
    // From the signature: an app's bundle name, a signing identifier's last part, or a file's name.
    public var name: String
    public var organization: String?
    // The leaf certificate's summary, such as Developer ID Application: Anthropic PBC (Q6L2SF6YDW).
    public var signer: String?
    public var executable: String?
    // What the client said over MCP, which is never its name or its key.
    public var reportedName: String?

    public init(
        key: String, kind: Kind, name: String, organization: String? = nil, signer: String? = nil,
        executable: String? = nil, reportedName: String? = nil
    ) {
        self.key = key
        self.kind = kind
        self.name = name
        self.organization = organization
        self.signer = signer
        self.executable = executable
        self.reportedName = reportedName
    }

    // Keys that start so are the guests', which no program's signature makes.
    public static let guestKeyPrefix = "guest:"
    // And so a token's, and a paired Mac's client's.
    public static let remoteKeyPrefix = "remote:"

    // `<client> on <Mac>`, with no longer durations than its kind has on the other Mac (ADR-0151 point 6).
    public static func onMac(_ client: AgentClient, mac: PairedMac) -> AgentClient {
        AgentClient(
            key: RemoteCredentialID.device(mac.id, client: client.key).clientKey, kind: client.kind,
            name: GuestText.printable("\(client.name) on \(mac.name)"), organization: client.organization,
            signer: client.signer, reportedName: client.reportedName)
    }

    public static func guest(of machine: VirtualMachineID, named name: String) -> AgentClient {
        AgentClient(key: guestKeyPrefix + machine.description, kind: .guest, name: "Programs in \(name)")
    }

    // The machine a guest client's key names.
    public var guestMachine: VirtualMachineID? {
        guard kind == .guest, key.hasPrefix(Self.guestKeyPrefix) else { return nil }
        return VirtualMachineID(String(key.dropFirst(Self.guestKeyPrefix.count)))
    }

    public static func unidentified(session: MachineOwner, reportedName: String?) -> AgentClient {
        AgentClient(
            key: "session:\(session.processIdentifier)@\(Int(session.startedAt.timeIntervalSince1970))",
            kind: .unidentified, name: "an unidentified program", reportedName: reportedName.map(GuestText.printable))
    }

    // One name everywhere the person sees the client.
    public func displayName(in words: Wording) -> String {
        let name = GuestText.inlineEscaped(name)
        return switch kind {
        case .unidentified: words("an unidentified program")
        case .guest: name
        case .adHoc, .unsigned: words("“\(name)” (unverified)")
        case .team, .apple: organization.map { words("“\(name)” by \(GuestText.inlineEscaped($0))") } ?? "“\(name)”"
        case .remote: words("token “\(name)”")
        }
    }

    public var displayName: String { displayName(in: .english) }

    public func reportedLine(in words: Wording) -> String? {
        reportedName.map { words("Calls itself \(GuestText.quoted($0)).") }
    }
}

// What a program's signature says, as Security reads it from the running process or its file.
public struct CodeSignature: Codable, Hashable, Sendable {
    public var executable: String
    // Without a signature, nothing but the path is known.
    public var isSigned: Bool
    public var identifier: String?
    public var teamIdentifier: String?
    // Part of macOS itself, such as a shell, env or Terminal.
    public var isPlatform: Bool
    // Anchored to Apple's own certificate rather than a developer's.
    public var isApple: Bool
    // Signed without a certificate.
    public var isAdHoc: Bool
    public var designatedRequirement: String?
    public var codeDirectoryHash: String?
    // The leaf certificate's organization and summary.
    public var organization: String?
    public var signer: String?
    // The bundle's name when the code is an app's main executable.
    public var bundleName: String?

    public init(
        executable: String, isSigned: Bool = true, identifier: String? = nil, teamIdentifier: String? = nil,
        isPlatform: Bool = false, isApple: Bool = false, isAdHoc: Bool = false, designatedRequirement: String? = nil,
        codeDirectoryHash: String? = nil, organization: String? = nil, signer: String? = nil, bundleName: String? = nil
    ) {
        self.executable = executable
        self.isSigned = isSigned
        self.identifier = identifier
        self.teamIdentifier = teamIdentifier
        self.isPlatform = isPlatform
        self.isApple = isApple
        self.isAdHoc = isAdHoc
        self.designatedRequirement = designatedRequirement
        self.codeDirectoryHash = codeDirectoryHash
        self.organization = organization
        self.signer = signer
        self.bundleName = bundleName
    }

    public var fileName: String {
        String(executable.split(separator: "/").last ?? Substring(executable))
    }
}

extension AgentClient {
    // Every name the person sees comes from here (ADR-0077 point 2).
    public init(signature: CodeSignature, reportedName: String? = nil) {
        let reported = reportedName.map { GuestText.printable($0) }
        let verified = signature.isSigned && !signature.isAdHoc
        if verified, let requirement = signature.designatedRequirement,
            !requirement.hasPrefix(Self.guestKeyPrefix), !requirement.hasPrefix(Self.remoteKeyPrefix),
            signature.teamIdentifier != nil || signature.isApple
        {
            let isTeam = signature.teamIdentifier != nil && !signature.isApple
            let name =
                signature.bundleName
                ?? (isTeam ? signature.identifier.map(Self.lastPart) : signature.identifier) ?? signature.fileName
            self.init(
                key: requirement, kind: isTeam ? .team : .apple, name: name,
                organization: isTeam ? signature.organization : "Apple", signer: signature.signer,
                executable: signature.executable, reportedName: reported)
        } else if signature.isSigned, let hash = signature.codeDirectoryHash {
            self.init(
                key: "cdhash:\(hash)", kind: .adHoc, name: signature.fileName, executable: signature.executable,
                reportedName: reported)
        } else {
            self.init(
                key: "path:\(signature.executable)", kind: .unsigned, name: signature.fileName,
                executable: signature.executable, reportedName: reported)
        }
    }

    // com.anthropic.claude-code names claude-code.
    static func lastPart(_ identifier: String) -> String {
        String(identifier.split(separator: ".").last ?? Substring(identifier))
    }
}

// What `osmates mcp` or `osmates agent` tells osmatesd when it opens an agent session. osmatesd reads the process's
// start time itself, while the process waits for the answer.
public struct AgentSessionHello: Codable, Hashable, Sendable {
    public enum Kind: Codable, Hashable, Sendable {
        // `osmates mcp`, whose session is its own process: the profile it was registered with and what the client
        // reported over MCP.
        case mcp(profile: AgentProfile, reportedName: String?)
        // `osmates agent`, whose session is the process of the client above it (ADR-0143).
        case command
    }

    // The `osmates` process itself.
    public var processIdentifier: Int32
    public var kind: Kind

    public init(processIdentifier: Int32, kind: Kind) {
        self.processIdentifier = processIdentifier
        self.kind = kind
    }
}

public struct AgentSession: Codable, Hashable, Sendable {
    // How the agent reaches osmatesd, which the sheet and the trail say (ADR-0143, ADR-0150).
    public enum Transport: String, Codable, Hashable, Sendable, CaseIterable {
        case mcp
        case command
        // MCP over HTTP through osmates-remoted.
        case http
        // MCP from a paired Mac's `osmates mcp --mac`, through both Macs' osmates-remoted (ADR-0151 point 6).
        case device
    }

    // `osmates mcp`, the client process above `osmates agent`, or a session of osmates-remoted.
    public var id: AgentSessionID
    public var client: AgentClient
    // The hello's for MCP, full for commands, the token's over HTTP, the other Mac's `--profile` from a paired Mac.
    public var profile: AgentProfile
    public var transport: Transport
    public var startedAt: Date
    // Over HTTP or from a paired Mac: where the client connected from and which era it speaks, which the trail records.
    public var remote: RemoteOrigin?

    public init(
        id: AgentSessionID, client: AgentClient, profile: AgentProfile, transport: Transport = .mcp,
        startedAt: Date = .now, remote: RemoteOrigin? = nil
    ) {
        self.id = id
        self.client = client
        self.profile = profile
        self.transport = transport
        self.startedAt = startedAt
        self.remote = remote
    }
}

// A remote session's connection: the listener, the client's address, its MCP era and the paired Mac it came from.
public struct RemoteOrigin: Codable, Hashable, Sendable {
    public enum Listener: String, Codable, Hashable, Sendable, CaseIterable {
        case local
        // This Network's, on port 7331 (ADR-0151).
        case device
        // The Funnel name's, for cloud clients (ADR-0194).
        case funnel
    }

    public var listener: Listener
    public var address: String
    public var era: RemoteEra
    public var device: DeviceReference?

    public init(listener: Listener = .local, address: String, era: RemoteEra, device: DeviceReference? = nil) {
        self.listener = listener
        self.address = address
        self.era = era
        self.device = device
    }
}

// Which way files go: from this Mac into a machine, or from a machine into this Mac.
public enum FolderAccess: String, Codable, Hashable, Sendable, CaseIterable {
    case from
    case into
}

// Folders of this Mac a lasting yes would give too much of (ADR-0282). Every path is resolved, with firmlinks followed.
public struct PersonalFolders: Sendable {
    var home: String
    var volumes: String

    public init(home: String, volumes: String = "/Volumes") {
        self.home = home
        self.volumes = volumes
    }

    public func isWide(_ folder: String) -> Bool {
        folder == "/" || (home + "/").hasPrefix(folder + "/") || folder == home + "/Library" || folder == volumes
    }

    public func isHidden(_ folder: String) -> Bool {
        guard folder.hasPrefix(home + "/") else { return false }
        if folder.dropFirst(home.count).contains("/.") { return true }
        // iCloud Drive and other clouds keep documents there.
        let clouds = ["Mobile Documents", "CloudStorage"].map { home + "/Library/" + $0 + "/" }
        return folder.hasPrefix(home + "/Library/") && !clouds.contains { (folder + "/").hasPrefix($0) }
    }
}

// What a yes is about (ADR-0282).
public enum PermissionTarget: Codable, Hashable, Sendable {
    case newMachines
    // All of it: screen, input, programs, files inside, snapshots, start and stop.
    case machine(VirtualMachineID)
    // A folder of this Mac and those in it, for every machine the client uses.
    case folder(path: String, access: FolderAccess)
    case forward(VirtualMachineID, PortForward)
    case destination(VirtualMachineID, EgressRule)
    case usb(VirtualMachineID, USBDeviceSelector)
    case deletion(VirtualMachineID)

    public var machine: VirtualMachineID? {
        switch self {
        case .newMachines, .folder: nil
        case .machine(let id), .forward(let id, _), .destination(let id, _), .usb(let id, _), .deletion(let id): id
        }
    }
}

public enum GrantDuration: String, Codable, Hashable, Sendable, CaseIterable, Comparable {
    // For the call that asked.
    case once
    // Until the asking session ends.
    case session
    case day = "24h"
    case always

    public static func < (lhs: GrantDuration, rhs: GrantDuration) -> Bool {
        allCases.firstIndex(of: lhs) ?? 0 < allCases.firstIndex(of: rhs) ?? 0
    }

    public func title(in words: Wording) -> String {
        switch self {
        case .once: words("This Time")
        case .session: words("This Session")
        case .day: words("24 Hours")
        case .always: words("Always")
        }
    }
}

public struct PermissionGrant: Codable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var clientKey: String
    public var target: PermissionTarget
    public var viewOnly: Bool
    // The folders the question named; one the machine shares since asks again.
    public var shares: [SharedFolder]
    public var duration: GrantDuration
    public var grantedAt: Date
    public var expiresAt: Date?
    // The asking session of a grant for once or for the session, which is never stored.
    public var session: AgentSessionID?

    // One client has one grant on a target for each session, and one for all.
    public init(
        id: UUID = UUID(), to client: AgentClient, on target: PermissionTarget, viewOnly: Bool = false,
        shares: [SharedFolder] = [], for duration: GrantDuration, session: AgentSessionID? = nil, at now: Date = .now
    ) throws(AgentAccessError) {
        guard duration <= client.kind.longest || duration == .once else {
            throw .durationNotAllowed(duration, client.kind)
        }
        guard duration > .session || session != nil else { throw .needsSession }
        if client.kind == .guest, client.guestMachine.map({ target == .machine($0) }) != true || viewOnly {
            throw .guestGrant
        }
        self.id = id
        clientKey = client.key
        self.target = target
        self.viewOnly = viewOnly
        self.shares = shares
        self.duration = duration
        grantedAt = now
        expiresAt =
            switch duration {
            case .once: now.addingTimeInterval(ApprovalRequest.lifetime)
            case .day: now.addingTimeInterval(24 * 60 * 60)
            case .session, .always: nil
            }
        self.session = duration > .session ? nil : session
    }

    public func isExpired(at now: Date) -> Bool {
        expiresAt.map { now >= $0 } ?? false
    }

    // As Permissions and `osmates agents list` say it.
    public func title(machineName: String?, in words: Wording) -> String {
        let name = machineName ?? target.machine?.description ?? ""
        return switch target {
        case .newMachines: words("Make virtual machines")
        case .machine where viewOnly: words("Look at “\(name)”")
        case .machine: words("Use “\(name)”")
        case .folder(let path, .from): words("Copy files from “\(GuestText.inlineEscaped(path))”")
        case .folder(let path, .into): words("Copy files into “\(GuestText.inlineEscaped(path))”")
        case .forward(_, let forward): words("Forward \(forward.description) to “\(name)”")
        case .destination(_, let rule): words("Connect “\(name)” to \(rule.description)")
        case .usb(_, let device): words("Attach USB device \(device.hexID) to “\(name)”")
        case .deletion: words("Delete “\(name)”")
        }
    }

    public func covers(_ share: SharedFolder) -> Bool {
        shares.contains { $0.folder == share.folder && (!$0.readOnly || share.readOnly) }
    }
}

// What a client may do with a machine, for `vm_list` and `vm_info`.
public enum MachineAccess: String, Codable, Hashable, Sendable, CaseIterable {
    // The first use asks the person.
    case asks
    case use
    case viewOnly = "view-only"
}

public struct KnownClient: Codable, Hashable, Sendable {
    public var client: AgentClient
    public var firstSeen: Date
    public var lastSeen: Date

    public init(client: AgentClient, firstSeen: Date, lastSeen: Date) {
        self.client = client
        self.firstSeen = firstSeen
        self.lastSeen = lastSeen
    }
}

// Permissions.json: the clients seen and the grants that outlive a session.
public struct PermissionBook: Codable, Hashable, Sendable {
    public var clients: [KnownClient]
    public var grants: [PermissionGrant]
    // Machines a client made and no longer has for that: End Session, Undo or the person took them back.
    public var taken: [String: Set<VirtualMachineID>]

    public init(
        clients: [KnownClient] = [], grants: [PermissionGrant] = [], taken: [String: Set<VirtualMachineID>] = [:]
    ) {
        self.clients = clients
        self.grants = grants
        self.taken = taken
    }

    public mutating func saw(_ client: AgentClient, at now: Date) {
        guard client.kind != .unidentified else { return }
        if let index = clients.firstIndex(where: { $0.client.key == client.key }) {
            clients[index].client = client
            clients[index].lastSeen = now
        } else {
            clients.append(KnownClient(client: client, firstSeen: now, lastSeen: now))
        }
    }

    // Grants of a session never reach the file.
    public var stored: PermissionBook {
        var book = self
        book.grants = grants.filter { $0.session == nil }
        return book
    }

    public func encoded() throws -> Data {
        let encoder = JSONEncoder.sortedPretty()
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(stored)
    }

    // A file it can't read grants nothing: the person is asked again.
    public static func decode(_ data: Data) -> PermissionBook {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode(PermissionBook.self, from: data)) ?? PermissionBook()
    }
}

public enum AgentAccessError: Error, Hashable, Sendable, Worded {
    case durationNotAllowed(GrantDuration, AgentClient.Kind)
    case needsSession
    case guestGrant

    public func description(in words: Wording) -> String {
        switch self {
        case .durationNotAllowed(_, let kind): kind.limit(in: words) ?? words("That is longer than was offered.")
        case .needsSession: words("Allow it for 24 hours or always: only an answer to a question is for a session.")
        case .guestGrant: words("Programs in a machine can be allowed that machine’s snapshots only.")
        }
    }
}

extension PermissionTarget: EncodedCases {
    public enum EncodedCase: String, CaseIterable, Hashable, Sendable {
        case newMachines, machine, folder, forward, destination, usb, deletion
    }

    public var encodedCase: EncodedCase {
        switch self {
        case .newMachines: .newMachines
        case .machine: .machine
        case .folder: .folder
        case .forward: .forward
        case .destination: .destination
        case .usb: .usb
        case .deletion: .deletion
        }
    }

    public init(from decoder: any Decoder) throws {
        let coded = try CaseDecoder<EncodedCase>(decoder)
        switch coded.name {
        case .newMachines: self = .newMachines
        case .machine: self = .machine(try coded.value("id"))
        case .folder: self = .folder(path: try coded.value("path"), access: try coded.value("access"))
        case .forward: self = .forward(try coded.value("id"), try coded.value("forward"))
        case .destination: self = .destination(try coded.value("id"), try coded.value("rule"))
        case .usb: self = .usb(try coded.value("id"), try coded.value("device"))
        case .deletion: self = .deletion(try coded.value("id"))
        }
    }

    public func encode(to encoder: any Encoder) throws {
        guard self != .newMachines else { return try CaseEncoder.name(encodedCase, to: encoder) }
        var values = CaseEncoder.values(encodedCase, to: encoder)
        try values.encodeIfPresent(machine, "id")
        switch self {
        case .newMachines, .machine, .deletion: break
        case .folder(let path, let access):
            try values.encode(path, "path")
            try values.encode(access, "access")
        case .forward(_, let forward): try values.encode(forward, "forward")
        case .destination(_, let rule): try values.encode(rule, "rule")
        case .usb(_, let device): try values.encode(device, "device")
        }
    }
}
