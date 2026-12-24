import AppKit
import CryptoKit
import Foundation
import OSMatesApplication
import OSMatesDomain
import OSMatesExpectations
import OSMatesInterface
import OSMatesPresentation
import OSMatesTesting
import SwiftUI
import Testing

// Settings > Remote over fakes: this Mac's key, the Mac it uses, and tokens named for the
// clients they are for.
@MainActor
struct RemoteFixtures {
    static let thisKey = DeviceFingerprint(spki: Data("alex's MacBook Pro".utf8))
    static let now = Date(timeIntervalSince1970: 1_793_700_000)

    struct Macs: KnownMacService {
        var macs: [KnownMac]

        func knownMacs(after sequence: UInt64?, waiting wait: Duration) async throws -> KnownMacList {
            if sequence != nil { try await Task.sleep(for: wait) }
            return KnownMacList(sequence: 1, macs: macs)
        }
        func addKnownMac(_ mac: KnownMac) async throws {}
        func updateKnownMac(_ mac: KnownMac) async throws {}
        func forgetKnownMac(_ name: String) async throws -> DeviceReference { throw CancellationError() }
        func macDeviceKeys() async throws -> MacDeviceKeys { throw CancellationError() }
    }

    struct Pairing: OtherMacPairing {
        func ask(_ address: String) async throws -> any OtherMacConversation { throw CancellationError() }
    }

    let service = FakeRemoteService()
    let devices: FakeRemoteDeviceService
    let nearby = FakeNearbyMacs()
    let settings: RemoteSettingsModel
    let pairing: PairingModel
    let nearbyMacs: NearbyMacsModel
    let known: KnownMacsModel
    let paired: PairedDevicesModel
    let library: LibraryModel

    init(
        local: Bool = false, network: Bool = false, tokens: Bool = false, isPaired: Bool = false,
        key: DeviceKeyProblem? = nil
    ) async throws {
        devices = FakeRemoteDeviceService(devices: RemoteDevices(thisMac: Self.thisKey, paired: [], reached: []))
        if local || network {
            _ = try await service.changeRemoteSettings(RemoteSettingsChange(local: local, network: network))
            await service.helperStarted()
            await service.report(fingerprint: Self.thisKey, key: key)
        }
        if tokens {
            _ = try await service.createRemoteToken(RemoteTokenRequest(name: "scripts", profile: .operator))
            _ = try await service.createRemoteToken(RemoteTokenRequest(name: "ci", profile: .readOnly, days: 30))
        }
        settings = RemoteSettingsModel(service: service, devices: devices)
        pairing = PairingModel(pairing: Pairing())
        nearbyMacs = NearbyMacsModel(nearby: nearby)
        let studio = KnownMac(
            id: .passkey(), deviceID: .passkey(), name: "Studio",
            fingerprint: DeviceFingerprint(spki: Data("Studio".utf8)),
            signingKey: Data(), sealingKey: Data(), addresses: [KnownMacAddress(host: "studio.local", port: 7331)],
            pairedAt: Self.now)
        known = KnownMacsModel(service: Macs(macs: isPaired ? [studio] : []))
        paired = try await Self.pairedDevices(isServed: network && key == nil, hasDevice: isPaired)
        library = try await SettingsFixtures().library
    }

    private static func pairedDevices(isServed: Bool, hasDevice: Bool) async throws -> PairedDevicesModel {
        let key = DeviceTLSKey(P256.Signing.PrivateKey().publicKey)
        let phone = PairedDevice(
            id: key.id, name: "iPhone", kind: .iPhone, model: "iPhone18,1", fingerprint: key.fingerprint,
            keys: PairedDeviceKeys(answer: JWK(P256.Signing.PrivateKey().publicKey)), pairedAt: now)
        let access = DeviceAccess(
            store: FakePairedDeviceStore(PairedDeviceBook(devices: hasDevice ? [phone] : [])),
            keys: FakeMacRemoteKeyStore(), audit: FakeAuditRecorder(), surroundings: .studio)
        if isServed { _ = try await access.answer(.serving(DeviceListenerReport(key: key, port: 7331))) }
        let model = PairedDevicesModel(service: access)
        let following = model.follow()
        defer { following.cancel() }
        try await eventually(timeout: .seconds(10)) { model.isServed == isServed && model.devices.isEmpty != hasDevice }
        return model
    }

    func pane() -> some View {
        RemoteSettingsView()
            .environment(settings)
            .environment(pairing)
            .environment(nearbyMacs)
            .environment(known)
            .environment(paired)
            .environment(library)
    }
}
