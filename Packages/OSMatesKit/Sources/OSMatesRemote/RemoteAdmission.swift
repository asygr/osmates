import Foundation
import OSMatesDomain

// Whose handshake with the remote API finishes (docs/remote-protocol.md section 3).
struct RemoteAdmission: Sendable {
    var devices: [DeviceFingerprint: DeviceListenerState.Device] = [:]
    var removed: Set<DeviceFingerprint> = []
    var windowUntil: Date?
    // The key a pairing is under way for, which may still read how it ended once the window is closed.
    var pairing: DeviceListenerState.Pairing?

    init() {}

    init(_ state: DeviceListenerState) {
        follow(state)
    }

    mutating func follow(_ state: DeviceListenerState) {
        devices = Dictionary(state.devices.map { ($0.fingerprint, $0) }) { first, _ in first }
        removed = Set(state.removed)
        windowUntil = state.windowUntil
        pairing = state.pairing
    }

    func admits(_ key: DeviceFingerprint, at now: Date) -> Bool {
        devices[key] != nil || removed.contains(key) || windowUntil.map { now < $0 } ?? false
            || isPairing(key, at: now)
    }

    func isPairing(_ key: DeviceFingerprint, at now: Date) -> Bool {
        pairing.map { $0.fingerprint == key && now < $0.expiresAt } ?? false
    }
}
