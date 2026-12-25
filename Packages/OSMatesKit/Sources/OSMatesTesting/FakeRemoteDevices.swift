import Foundation
import OSMatesApplication
import OSMatesDomain
import Synchronization

// Lines in memory: what the helper writes `lines` yields, and what the other side sends `sent` keeps.
public final class FakeLineChannel: LineChannel, Sendable {
    public let lines: AsyncStream<Data>
    private let continuation: AsyncStream<Data>.Continuation
    private let state = Mutex((sent: [Data](), finished: false, closed: false, refusing: false))

    public init() {
        (lines, continuation) = AsyncStream.makeStream(bufferingPolicy: .unbounded)
    }

    public var sent: [Data] { state.withLock { $0.sent } }
    public var finished: Bool { state.withLock { $0.finished } }
    public var closed: Bool { state.withLock { $0.closed } }

    // The helper's side.
    public func deliver(_ line: Data) {
        continuation.yield(line)
    }

    public func end() {
        continuation.finish()
    }

    // Sends fail from now on, as after the helper's end went.
    public func refuse() {
        state.withLock { $0.refusing = true }
    }

    public func send(_ line: Data) async -> Bool {
        state.withLock { state in
            guard !state.refusing, !state.closed else { return false }
            state.sent.append(line)
            return true
        }
    }

    public func finishWriting() {
        state.withLock { $0.finished = true }
    }

    public func close() {
        state.withLock { $0.closed = true }
        continuation.finish()
    }
}

// osmatesd's side of This Network for the helper's tests: the dials and the device key's asks it takes back.
public final class FakeRemoteDeviceHelper: RemoteDeviceHelperService, Sendable {
    public struct Dialed: Sendable {
        public var dial: RemoteDialID
        public var outcome: RemoteDialOutcome
        public var socket: FileHandle?
    }

    private let state = Mutex(
        (reports: [RemoteNetworkState](), dialed: [Dialed](), keysDone: [(DeviceKeyRequest, DeviceKeyOutcome)]()))

    public init() {}

    public var reports: [RemoteNetworkState] { state.withLock { $0.reports } }
    public var dialed: [Dialed] { state.withLock { $0.dialed } }
    public var keysDone: [(DeviceKeyRequest, DeviceKeyOutcome)] { state.withLock { $0.keysDone } }

    public func reportNetwork(_ report: RemoteNetworkState) async throws {
        state.withLock { $0.reports.append(report) }
    }

    public func deviceKeyDone(_ request: DeviceKeyRequest, _ outcome: DeviceKeyOutcome) async throws {
        state.withLock { $0.keysDone.append((request, outcome)) }
    }

    // A copy of the descriptor, as XPC hands osmatesd one, since the helper closes its own once this returns.
    public func dialed(_ dial: RemoteDialID, _ outcome: RemoteDialOutcome, socket: FileHandle?) async throws {
        let copy = socket.map { FileHandle(fileDescriptor: dup($0.fileDescriptor), closeOnDealloc: true) }
        state.withLock { $0.dialed.append(Dialed(dial: dial, outcome: outcome, socket: copy)) }
    }
}

// The person's paired devices and this Mac's key for the app's models, in memory.
public actor FakeRemoteDeviceService: RemoteDeviceService {
    public private(set) var devices: RemoteDevices
    public private(set) var unpaired: [String] = []
    public private(set) var keyAsks: [DeviceKeyRequest.Action] = []
    // What the next ask of the device key comes to; a new key drops every pairing.
    public var keyOutcome: DeviceKeyOutcome = .ready(DeviceFingerprint(spki: Data("this Mac".utf8)))

    public init(devices: RemoteDevices = RemoteDevices(thisMac: nil, paired: [], reached: [])) {
        self.devices = devices
    }

    public func remoteDevices() async throws -> RemoteDevices { devices }

    public func unpairDevice(_ name: String) async throws -> DeviceReference {
        unpaired.append(name)
        if let device = devices.paired.first(where: { $0.id.rawValue == name || $0.name == name }) {
            devices.paired.removeAll { $0.id == device.id }
            return DeviceReference(id: device.id, name: device.name, fingerprint: device.fingerprint)
        }
        if let mac = devices.reached.first(where: { $0.id.rawValue == name || $0.name == name }) {
            devices.reached.removeAll { $0.id == mac.id }
            return DeviceReference(id: mac.id, name: mac.name, fingerprint: mac.fingerprint)
        }
        guard let passkey = devices.passkeys.first(where: { $0.id.rawValue == name || $0.name == name }) else {
            throw ServiceError.invalidInput(FailureReason(RemoteDeviceProblem.noSuchMac(name)))
        }
        devices.passkeys.removeAll { $0.id == passkey.id }
        return DeviceReference(id: passkey.id, name: passkey.name, fingerprint: passkey.fingerprint)
    }

    public func setKeyOutcome(_ outcome: DeviceKeyOutcome) {
        keyOutcome = outcome
    }

    public func allowDeviceKey() async throws -> RemoteStatus {
        keyAsks.append(.allow)
        return keyStatus()
    }

    public func renewDeviceKey() async throws -> DeviceKeyRenewal {
        keyAsks.append(.renew)
        guard case .ready(let fingerprint) = keyOutcome else { throw ServiceError.remoteUnavailable("no new key") }
        let dropped =
            devices.paired.map { DeviceReference(id: $0.id, name: $0.name, fingerprint: $0.fingerprint) }
            + devices.reached.map { DeviceReference(id: $0.id, name: $0.name, fingerprint: $0.fingerprint) }
        devices = RemoteDevices(thisMac: fingerprint, paired: [], reached: [])
        return DeviceKeyRenewal(status: keyStatus(), dropped: dropped)
    }

    private func keyStatus() -> RemoteStatus {
        let problem: DeviceKeyProblem? = if case .refused(let problem) = keyOutcome { problem } else { nil }
        return RemoteStatus(
            settings: RemoteSettings(network: true), tokens: 0, connections: 0, helperRunning: true,
            networkListening: problem == nil, networkProblem: problem.map { .remote(.notListening($0)) },
            fingerprint: devices.thisMac,
            deviceKey: problem, pairedDevices: devices.paired.count, reachedMacs: devices.reached.count)
    }
}
