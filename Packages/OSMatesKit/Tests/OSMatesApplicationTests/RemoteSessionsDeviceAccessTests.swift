import CryptoKit
import Foundation
import OSMatesDomain
import OSMatesExpectations
import OSMatesTesting
import Testing

@testable import OSMatesApplication

// The remote API's devices within what osmatesd tells its helper, and what ends them with This Network (ADR-0266).
@Suite(.timeLimit(.minutes(1))) struct RemoteSessionsDeviceAccessTests {
    let world = AgentWorld()
    let devices: FakePairedDeviceStore
    let keys = FakeMacRemoteKeyStore()
    let api: DeviceAccess
    let remote: RemoteSessions
    let phone: PairedDevice
    let report = DeviceListenerReport(key: DeviceTLSKey(P256.Signing.PrivateKey().publicKey), port: 7341)

    init() async throws {
        let key = DeviceTLSKey(P256.Signing.PrivateKey().publicKey)
        phone = PairedDevice(
            id: key.id, name: "Phone", kind: .iPhone, fingerprint: key.fingerprint,
            keys: PairedDeviceKeys(answer: JWK(P256.Signing.PrivateKey().publicKey)), pairedAt: .now)
        devices = FakePairedDeviceStore(PairedDeviceBook(devices: [phone]))
        api = DeviceAccess(
            store: devices, keys: keys, audit: FakeAuditRecorder(), surroundings: .studio,
            timing: .init(poll: .milliseconds(2)))
        remote = RemoteSessions(
            store: FakeRemoteStore(settings: RemoteSettings(network: true)), access: world.access,
            launcher: FakeRemoteHelperLauncher(),
            timing: RemoteSessions.Timing(poll: .milliseconds(5), wakePause: .milliseconds(10)), api: api)
        await remote.helperConnected()
        _ = try await api.answer(.serving(report))
        try await remote.reportNetwork(.listening)
    }

    func state() async throws -> RemoteHelperState { try await remote.helperState(after: nil, waiting: .zero) }
    func status() async throws -> PairedDevicesStatus {
        try await api.pairedDevicesStatus(after: nil, waiting: .zero)
    }

    @Test func aChangeOfTheDevicesEndsTheHelpersWait() async throws {
        let first = try await state()
        #expect(first.api.macID == keys.keys.macID && first.api.devices.map(\.id) == [phone.id])
        #expect(try await remote.pairedReference(phone.id) == phone.reference)

        async let opened = remote.helperState(after: first.sequence, waiting: .seconds(30))
        _ = try await api.openDeviceWindow(.compare)
        let second = try await opened
        #expect(second.sequence > first.sequence && second.api.windowUntil != nil)

        async let removed = remote.helperState(after: second.sequence, waiting: .seconds(30))
        _ = try await api.removePairedDevice(phone.id)
        let third = try await removed
        #expect(third.api.devices.isEmpty && third.api.removed == [phone.fingerprint])
    }

    // A program of a paired Mac is an agent here as any other, until that Mac is removed.
    @Test func anotherMacsAgentGoesWithItsMac() async throws {
        await remote.start()
        let key = DeviceTLSKey(P256.Signing.PrivateKey().publicKey)
        let mac = PairedDevice(
            id: key.id, name: "Laptop", kind: .mac, fingerprint: key.fingerprint,
            keys: PairedDeviceKeys(answer: JWK(P256.Signing.PrivateKey().publicKey)), pairedAt: .now)
        _ = try await api.changeBook { $0.add(mac) }
        func hello(_ device: RemoteDeviceID) -> RemoteAgentHello {
            RemoteAgentHello(
                credential: .device(
                    device, DeviceMCPHello(client: RemoteDeviceSessionsTests.claude, profile: .readOnly)),
                era: .legacy, address: "192.168.1.20:52160")
        }
        let (session, info, _) = try await remote.open(hello(mac.id))
        #expect(session.client.name == "claude-code on Laptop" && session.profile == .readOnly)
        #expect(session.remote?.device == mac.reference && session.transport == .device)
        await #expect(throws: ServiceError.deviceNotAllowed("it isn't paired with this Mac")) {
            try await remote.open(hello(phone.id))
        }
        let before = try await state()
        #expect(before.open.contains(info.id))
        _ = try await api.removePairedDevice(mac.id)
        try await eventually { try await !state().open.contains(info.id) }
    }

    // A helper that starts again isn't the person turning it off.
    @Test func onlyThePersonTurnsQuestionsInICloudOff() async throws {
        #expect(await !api.isOn)
        await remote.start()
        #expect(await api.isOn)
        await remote.helperEnded()
        #expect(await api.isOn)
        _ = try await remote.changeRemoteSettings(RemoteSettingsChange(network: false))
        #expect(await !api.isOn)
        _ = try await api.answer(.serving(report))
        #expect(await !api.isOn, "a helper that heard late")
    }

    enum End: CaseIterable { case networkOff, noListener, helperGone }

    @Test(arguments: End.allCases) func theWindowEndsWithTheListener(_ end: End) async throws {
        _ = try await api.openDeviceWindow(.scan)
        let before = try await state()
        switch end {
        case .networkOff: _ = try await remote.changeRemoteSettings(RemoteSettingsChange(network: false))
        case .noListener: try await remote.reportNetwork(.failed("the port is taken"))
        case .helperGone: await remote.helperEnded()
        }
        let status = try await self.status()
        #expect(!status.isServed && status.window == nil && status.devices.map(\.id) == [phone.id])
        let after = try await state()
        #expect(after.api.macID == nil && after.api.windowUntil == nil && after.sequence > before.sequence)

        // A helper that serves on, or the next one, says so once it reads that state.
        _ = try await api.answer(.serving(report))
        #expect(try await state().api.macID == (end == .networkOff ? nil : keys.keys.macID))
        #expect(try await self.status().window == nil)
    }

    @Test func theWindowStaysWhileAnotherHelperServes() async throws {
        await remote.helperConnected()
        _ = try await api.openDeviceWindow(.scan)
        await remote.helperEnded()
        #expect(try await status().window != nil)
    }

    @Test func aNewKeyOfThisMacDropsTheDevices() async throws {
        let renewing = Task { try await remote.renewDeviceKey() }
        try await eventually(timeout: .seconds(10)) { try await state().keyRequest != nil }
        try await remote.deviceKeyDone(
            try #require(try await state().keyRequest), .ready(DeviceFingerprint(spki: Data("new".utf8))))
        #expect(try await renewing.value.dropped == [phone.reference])
        let api = try await state().api
        #expect(api.devices.isEmpty && api.removed.isEmpty && devices.book == PairedDeviceBook())
    }
}
