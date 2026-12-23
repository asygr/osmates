import CryptoKit
import Foundation
import OSMatesApplication
import OSMatesDomain
import Synchronization

// The remote API's devices and kept requests in memory.
public final class FakePairedDeviceStore: PairedDeviceStore {
    private struct State {
        var book = PairedDeviceBook()
        var attempts: [String: DeviceAttempt] = [:]
        var failure: (any Error & Sendable)?
        var readFailure: (any Error & Sendable)?
    }

    private let state = Mutex(State())

    public init(_ book: PairedDeviceBook = PairedDeviceBook()) {
        state.withLock { $0.book = book }
    }

    // Each write throws `error` from now on, or works again with nil.
    public func failWrites(with error: (any Error & Sendable)?) {
        state.withLock { $0.failure = error }
    }

    public func failReads(with error: (any Error & Sendable)?) {
        state.withLock { $0.readFailure = error }
    }

    public var book: PairedDeviceBook { state.withLock { $0.book } }
    public var attempts: [DeviceAttempt] { state.withLock { Array($0.attempts.values) } }

    public func load() throws -> PairedDeviceBook {
        if let failure = state.withLock({ $0.readFailure }) { throw failure }
        return book
    }

    public func save(_ book: PairedDeviceBook) throws {
        try write { $0.book = book }
    }

    public func attempt(of device: RemoteDeviceID, key: String) throws -> DeviceAttempt? {
        state.withLock { $0.attempts[Self.name(device, key)] }
    }

    public func save(_ attempt: DeviceAttempt) throws {
        try write { $0.attempts[Self.name(attempt.device, attempt.key)] = attempt }
    }

    public func removeAttempt(of device: RemoteDeviceID, key: String) throws {
        try write { $0.attempts[Self.name(device, key)] = nil }
    }

    public func removeAttempts(of device: RemoteDeviceID) throws {
        try write { $0.attempts = $0.attempts.filter { $0.value.device != device } }
    }

    public func removeOldAttempts(at now: Date) throws {
        try write { $0.attempts = $0.attempts.filter { !$0.value.isOver(at: now) } }
    }

    private static func name(_ device: RemoteDeviceID, _ key: String) -> String { "\(device) \(key)" }

    private func write(_ body: (inout State) -> Void) throws {
        try state.withLock { state in
            if let failure = state.failure { throw failure }
            body(&state)
        }
    }
}

// Software keys, in place of the keychain, which no test touches.
public final class FakeMacRemoteKeyStore: MacRemoteKeyStore {
    public let keys = MacRemoteKeys(
        signing: P256.Signing.PrivateKey(), sealing: P256.KeyAgreement.PrivateKey(),
        requests: SymmetricKey(size: .bits256))
    private let failure: Mutex<(any Error & Sendable)?>

    public init(failure: (any Error & Sendable)? = nil) {
        self.failure = Mutex(failure)
    }

    public func fail(with error: (any Error & Sendable)?) {
        failure.withLock { $0 = error }
    }

    public func macRemoteKeys() throws -> MacRemoteKeys {
        if let failure = failure.withLock({ $0 }) { throw failure }
        return keys
    }
}

extension DeviceAccess.Surroundings {
    // A Mac on one network, with a machine's network beside it.
    public static let studio = DeviceAccess.Surroundings(
        name: { "Studio" }, localName: { "studio" },
        outline: {
            MacOutline(
                model: "Mac16,11", macOSVersion: "27.1", appVersion: "0.9.0", cpuCount: 12, memorySize: 64 << 30,
                runningMacOSMachines: 2, viewsPerMachine: 2,
                volumes: [MachineVolume(id: "internal", name: "Macintosh HD", isStartup: true)])
        },
        interfaces: {
            [("lo0", "127.0.0.1", 8), ("en0", "192.168.1.20", 24), ("bridge100", "10.77.0.1", 24)].compactMap { entry in
                IPAddress(entry.1).map {
                    HostInterfaceRange(
                        interface: entry.0, address: $0, prefixLength: entry.2, isLoopback: entry.0 == "lo0",
                        isPointToPoint: false)
                }
            }
        }, services: { ["en0"] }, machineNetworks: { [IPRange("10.77.0.0/24")].compactMap(\.self) })
}
