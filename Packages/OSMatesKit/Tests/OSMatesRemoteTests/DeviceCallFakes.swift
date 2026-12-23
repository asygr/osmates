import Crypto
import Foundation
import OSMatesApplication
import OSMatesDomain
import OSMatesTesting

@testable import OSMatesRemote

// An osmatesd that has one word for every request and no answer to any other call.
struct FixedCalls: DeviceCallService {
    var admission = DeviceAdmission.refused(.turnedOff)
    let calls = Shared<[DeviceCall]>([])

    func answer(_ call: DeviceCall) async throws -> DeviceReply {
        calls.withLock { $0.append(call) }
        if case .begin = call { return .admission(admission) }
        return .refused(.turnedOff)
    }
}

// osmatesd's own half in this process, over a store and keys in memory.
struct DeviceWorld: Sendable {
    let store: FakePairedDeviceStore
    let keys = FakeMacRemoteKeyStore()
    let audit = FakeAuditRecorder()
    let access: DeviceAccess
    let questions = Shared(0)

    init(_ devices: [PairedDevice] = [], now: @escaping @Sendable () -> Date = { .now }) {
        store = FakePairedDeviceStore(PairedDeviceBook(devices: devices))
        access = DeviceAccess(
            store: store, keys: keys, audit: audit, surroundings: .studio,
            timing: DeviceAccess.Timing(poll: .milliseconds(5)), now: now,
            presentQuestion: { [questions] in questions.withLock { $0 += 1 } })
    }

    static func device(
        _ key: P256.Signing.PublicKey = P256.Signing.PrivateKey().publicKey, name: String = "Phone",
        kind: PairedDevice.Kind = .iPhone, confirmation: P256.Signing.PublicKey? = nil
    ) -> PairedDevice {
        let tls = DeviceTLSKey(key)
        return PairedDevice(
            id: tls.id, name: name, kind: kind, fingerprint: tls.fingerprint,
            keys: PairedDeviceKeys(
                answer: JWK(P256.Signing.PrivateKey().publicKey), confirmation: confirmation.map { JWK($0) }),
            pairedAt: .now)
    }
}

extension DeviceTLSKey {
    static func random() -> DeviceTLSKey { DeviceTLSKey(P256.Signing.PrivateKey().publicKey) }
}
