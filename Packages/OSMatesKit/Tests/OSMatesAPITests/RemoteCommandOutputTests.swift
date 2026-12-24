import CryptoKit
import Foundation
import OSMatesAPI
import OSMatesApplication
import OSMatesClients
import OSMatesDomain
import OSMatesTesting
import Testing

// ADR-0130 points 4 and 5, ADR-0150 point 6.
@Suite(.timeLimit(.minutes(1))) struct RemoteCommandOutputTests {
    static let repository = ReferenceVocabulary.repository(of: #filePath)

    let remote: RemoteSessions

    init() {
        let library = MachineLibrary.fake(store: FakeMachineStore())
        let access = AgentAccess(
            store: FakePermissionStore(), identities: FakeCodeIdentity(), processes: FakeProcessMonitor(),
            presenter: FakeApprovalPresenter(), files: FakeHostFileSystem(), library: library,
            commandLineIdentifier: FakeCodeIdentity.commandLineIdentifier)
        remote = RemoteSessions(store: FakeRemoteStore(), access: access, launcher: FakeRemoteHelperLauncher())
    }

    // The bytes the command prints, against its schema under docs/reference/schemas/0/cli/remote.
    static func check<Output: Codable>(_ output: Output, _ command: String) throws {
        let printed = try CommandLineJSON.document(output)
        let file = repository.appending(path: "docs/reference/schemas/0/cli/remote/\(command).json")
        for validator in [
            try SchemaValidator(try TypeSchema.document(for: Output.self, context: .commandLine)),
            try SchemaValidator(file: file),
        ] {
            let violations = try validator.violations(of: printed, mode: .strict)
            #expect(violations.isEmpty, "remote \(command): \(violations)")
        }
    }

    @Test func everyOutputMeetsItsCommandsSchema() async throws {
        try Self.check(try await remote.remoteStatus(), "status")
        try Self.check(try await remote.remoteTokens(), "tokens")
        try Self.check(try await remote.remoteConnections(), "connections")
        try Self.check(try await remote.changeRemoteSettings(RemoteSettingsChange(local: true)), "set")

        let ci = try await remote.createRemoteToken(RemoteTokenRequest(name: "ci", profile: .readOnly, days: 30))
        let mine = try await remote.createRemoteToken(RemoteTokenRequest(name: "my “script” ✓"))
        try Self.check(ci, "token/create")
        try Self.check(mine, "token/create")

        _ = try await remote.open(
            RemoteAgentHello(
                credential: .token(RemoteTokenDigest(of: ci.secret)), era: .modern, address: "127.0.0.1:52144",
                reportedName: HostileGuest.hostile))
        _ = try await remote.open(
            RemoteAgentHello(
                credential: .token(RemoteTokenDigest(of: mine.secret)), era: .legacy, address: "127.0.0.1:52145"))
        let connections = try await remote.remoteConnections()
        #expect(connections.map(\.era) == [.modern, .legacy] && connections.first?.reportedName != nil)
        try Self.check(connections, "connections")
        let tokens = try await remote.remoteTokens()
        #expect(tokens.count == 2 && tokens.allSatisfy { $0.lastUsedAt != nil })
        try Self.check(tokens, "tokens")
        try Self.check(try await remote.remoteStatus(), "status")
        try Self.check(try await remote.changeRemoteSettings(RemoteSettingsChange(local: false)), "set")
    }

    // The cloud clients the person allowed, and Remote's status and settings with them on (ADR-0194).
    @Test func cloudClientsOutputsMeetTheirSchemas() async throws {
        let site = try #require(TailnetName("studio.tail1234.ts.net"))
        let grant = CloudGrant(
            client: CloudClientFacts(
                clientID: "https://claude.ai/oauth/mcp-oauth-client-metadata", name: "Claude “test” ✓",
                redirectHost: "claude.ai", documentHost: "claude.ai", localhostOnly: false),
            profile: .readOnly, approvedWith: "iPhone", createdAt: .now, lastUsedAt: .now,
            expiresAt: .now.addingTimeInterval(30 * 24 * 60 * 60))
        let store = FakeRemoteStore(
            settings: RemoteSettings(tailnet: true, cloudClients: true),
            cloud: CloudClientBook(
                grants: [
                    CloudGrantRecord(
                        grant: grant, resource: CloudListener.resource(site), scope: "mcp",
                        refresh: RemoteTokenDigest(of: "osr_x"))
                ]))
        let remote = RemoteSessions(store: store, access: Self.access(), launcher: FakeRemoteHelperLauncher())
        try await remote.reportTailnet(.serving(site))
        try await remote.reportCloud(.failed(.portInUse("a web server")))
        let grants = try await remote.cloudGrants()
        #expect(grants == [grant])
        try Self.check(grants, "clients/list")
        try Self.check([CloudGrant](), "clients/list")
        let status = try await remote.remoteStatus()
        #expect(status.settings.cloudClients && status.cloudGrants == 1)
        try Self.check(status, "status")
        try await remote.revokeCloudGrant(grant.id)
        try Self.check(try await remote.cloudGrants(), "clients/revoke")
        try Self.check(try await remote.changeRemoteSettings(RemoteSettingsChange(cloudClients: false)), "set")
    }

    // A paired Mac's session, the devices this Mac takes and the Macs it reaches (ADR-0279).
    @Test func pairedMacsOutputsMeetTheirSchemas() async throws {
        let key = DeviceTLSKey(P256.Signing.PrivateKey().publicKey)
        var laptop = PairedDevice(
            id: key.id, name: "Laptop “test” ✓", kind: .mac, model: "Mac16,1", fingerprint: key.fingerprint,
            keys: PairedDeviceKeys(answer: JWK(P256.Signing.PrivateKey().publicKey)), pairedAt: .now)
        laptop.lastUsedAt = .now
        let known = KnownMacs(store: Macs(), maker: Keys(), model: "Mac16,10")
        let signing = P256.Signing.PrivateKey().publicKey
        try await known.addKnownMac(
            KnownMac(
                id: try #require(RemoteDeviceID(JWK(signing).thumbprint)), deviceID: key.id, name: "Studio",
                fingerprint: DeviceFingerprint(spki: Data("studio".utf8)), signingKey: signing.x963Representation,
                sealingKey: P256.KeyAgreement.PrivateKey().publicKey.x963Representation,
                addresses: [KnownMacAddress(host: "fd7a::2", port: 7400)], pairedAt: .now))
        let store = FakeRemoteStore(
            settings: RemoteSettings(network: true),
            devices: RemoteDeviceBook(thisMac: DeviceFingerprint(spki: Data("this".utf8))))
        let api = DeviceAccess(
            store: FakePairedDeviceStore(PairedDeviceBook(devices: [laptop])), keys: FakeMacRemoteKeyStore(),
            audit: FakeAuditRecorder(), surroundings: .studio)
        let remote = RemoteSessions(
            store: store, access: Self.access(), launcher: FakeRemoteHelperLauncher(), api: api, knownMacs: known)
        let devices = try await remote.remoteDevices()
        #expect(devices.paired.count == 1 && devices.reached.count == 1)
        try Self.check(devices, "devices")
        try Self.check(RemoteDevices(thisMac: nil, paired: [], reached: []), "devices")
        _ = try await remote.open(
            RemoteAgentHello(
                credential: .device(
                    laptop.id,
                    DeviceMCPHello(
                        client: AgentClient(key: "cdhash:ab", kind: .adHoc, name: HostileGuest.hostile),
                        profile: .readOnly)),
                era: .modern, address: "192.168.1.20:52160"))
        let connections = try await remote.remoteConnections()
        #expect(connections.map(\.device) == [laptop.id])
        try Self.check(connections, "connections")
        try Self.check(try await remote.remoteStatus(), "status")

        // A new key invalidates existing pairings.
        try await remote.reportNetwork(.keyRefused(.needsPermission))
        let refused = try await remote.remoteStatus()
        #expect(refused.deviceKey == .needsPermission)
        try Self.check(refused, "status")
        let renewing = Task { try await remote.renewDeviceKey() }
        var request: DeviceKeyRequest?
        while request == nil {
            request = try await remote.helperState(after: nil, waiting: .zero).keyRequest
            try await Task.sleep(for: .milliseconds(5))
        }
        try await remote.deviceKeyDone(try #require(request), .ready(DeviceFingerprint(spki: Data("new".utf8))))
        let renewal = try await renewing.value
        #expect(renewal.dropped.count == 2)
        try Self.check(renewal, "key/new")
        try Self.check(renewal.status, "key/allow")
        try Self.check(try await remote.changeRemoteSettings(RemoteSettingsChange(network: false)), "set")
    }

    private struct Macs: KnownMacStore {
        func knownMacs() throws -> KnownMacBook { KnownMacBook() }
        func save(_ book: KnownMacBook) throws {}
        func deviceKeys() throws -> MacDeviceKeys? { nil }
        func save(_ keys: MacDeviceKeys) throws {}
    }

    private struct Keys: MacDeviceKeyMaker {
        func makeAnswerKey() throws -> MacDeviceKeys.Key { throw CancellationError() }
        func makeConfirmationKey() throws -> MacDeviceKeys.Key? { nil }
    }

    // The browser at the tailnet name: its state, a passkey's link and the passkeys listed (ADR-0174).
    @Test func tailnetBrowsersOutputsMeetTheirSchemas() async throws {
        let site = try #require(TailnetName("studio.tail1234.ts.net"))
        let store = FakeRemoteStore(settings: RemoteSettings(tailnet: true))
        let remote = RemoteSessions(store: store, access: Self.access(), launcher: FakeRemoteHelperLauncher())
        await remote.helperConnected()
        try await remote.reportTailnet(.failed(.httpsOff(site)))
        try Self.check(try await remote.remoteStatus(), "status")
        try await remote.reportTailnet(.failed(.certificate("“quoted” ✓")))
        try Self.check(try await remote.remoteStatus(), "status")
        try await remote.reportTailnet(.serving(site))
        let status = try await remote.remoteStatus()
        #expect(status.tailnet.url == "https://studio.tail1234.ts.net:7332/")
        try Self.check(status, "status")
        let invite = try await remote.invitePasskey()
        try Self.check(invite, "passkey/add")
        let code = String(invite.link.split(separator: "#").last ?? "")
        _ = try await remote.registerPasskey(
            PasskeyRegistration(
                code: code, name: "My “iPhone” ✓", site: site, credential: Data([1, 2, 3]),
                publicKey: P256.Signing.PrivateKey().publicKey.derRepresentation, signCount: 0))
        let devices = try await remote.remoteDevices()
        #expect(devices.passkeys.count == 1)
        try Self.check(devices, "devices")
        try Self.check(try await remote.changeRemoteSettings(RemoteSettingsChange(tailnet: false)), "set")
    }

    static func access() -> AgentAccess {
        AgentAccess(
            store: FakePermissionStore(), identities: FakeCodeIdentity(), processes: FakeProcessMonitor(),
            presenter: FakeApprovalPresenter(), files: FakeHostFileSystem(),
            library: MachineLibrary.fake(store: FakeMachineStore()),
            commandLineIdentifier: FakeCodeIdentity.commandLineIdentifier)
    }
}
