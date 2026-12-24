import Foundation
import OSMatesDomain

// The devices of the remote API, for the person at this Mac (docs/remote-protocol.md section 4). Only the app asks:
// what a device may do starts with an answer in its window.
public protocol PairedDeviceService: Sendable {
    // Once its sequence is past `after`, waiting up to `wait`.
    func pairedDevicesStatus(after sequence: UInt64?, waiting wait: Duration) async throws -> PairedDevicesStatus
    // One window at a time: it takes the place of an open one, and of the question it brought.
    func openDeviceWindow(_ method: DevicePairingMethod) async throws -> PairedDevicesStatus
    func closeDeviceWindow() async throws
    func answerDevicePairing(_ id: UUID, allow: Bool) async throws -> DevicePairingAnswer
    // With its Watches. It is told at its next request.
    func removePairedDevice(_ id: RemoteDeviceID) async throws -> DeviceReference
    // `mac` is the one of a store both Macs use, by its device ID there; nil lets it send nothing again.
    func allowArrivals(from device: RemoteDeviceID, as mac: String?) async throws
}

// What osmates-remoted asks for the remote API's requests.
public protocol DeviceCallService: Sendable {
    func answer(_ call: DeviceCall) async throws -> DeviceReply
}

// The worker's socket of a machine's screen, for the request osmatesd admitted as `run` (ADR-0267).
public protocol DeviceScreenOpener: Sendable {
    func openScreen(of machine: String, run: UUID) async throws -> FileHandle
}

// A machine's SSH port for the request osmatesd admitted as `run`, with the device's key in the machine's account. The
// stream is nil unless the reply is `terminal` (ADR-0276).
public protocol DeviceTerminalOpener: Sendable {
    func openTerminal(in machine: String, key: String, run: UUID) async throws -> (DeviceReply, FileHandle?)
}

// What osmatesd keeps of the devices: who they are, and what their Idempotency-Keys stood for.
public protocol PairedDeviceStore: Sendable {
    // Empty when nothing was stored yet.
    func load() throws -> PairedDeviceBook
    func save(_ book: PairedDeviceBook) throws
    func attempt(of device: RemoteDeviceID, key: String) throws -> DeviceAttempt?
    // On permanent storage when it returns. The device's oldest go past `DeviceAttempt.perDevice`.
    func save(_ attempt: DeviceAttempt) throws
    func removeAttempt(of device: RemoteDeviceID, key: String) throws
    func removeAttempts(of device: RemoteDeviceID) throws
    // Those that are over.
    func removeOldAttempts(at now: Date) throws
}

// Made at the first call, and the same from then on.
public protocol MacRemoteKeyStore: Sendable {
    func macRemoteKeys() throws -> MacRemoteKeys
}
