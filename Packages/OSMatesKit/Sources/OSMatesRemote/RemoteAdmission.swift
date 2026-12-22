import Foundation
import OSMatesDomain
import Security

// Whose handshake with the remote API finishes (docs/remote-protocol.md section 3).
struct RemoteAdmission: Sendable {
    // The key a pairing is under way for, which may still read how it ended once the window is closed.
    struct Pairing: Sendable {
        var key: DeviceFingerprint
        var expiresAt: Date
    }

    var paired: [DeviceFingerprint: RemoteDeviceID] = [:]
    var removed: Set<DeviceFingerprint> = []
    var windowUntil: Date?
    var pairing: Pairing?

    init() {}

    init(_ state: RemoteHelperState) {
        follow(state)
    }

    mutating func follow(_ state: RemoteHelperState) {
        paired = Dictionary(state.paired.map { ($0.fingerprint, $0.id) }) { first, _ in first }
        removed = Set(state.removed)
        windowUntil = state.pairingUntil
    }

    func admits(_ key: DeviceFingerprint, at now: Date) -> Bool {
        paired[key] != nil || removed.contains(key) || windowUntil.map { now < $0 } ?? false
            || isPairing(key, at: now)
    }

    func isPairing(_ key: DeviceFingerprint, at now: Date) -> Bool {
        pairing.map { $0.key == key && now < $0.expiresAt } ?? false
    }
}
