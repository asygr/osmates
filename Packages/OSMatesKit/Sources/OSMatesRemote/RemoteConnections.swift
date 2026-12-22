import Foundation
import NIOCore
import OSMatesDomain
import OSMatesRemoteAPI

// Who sent a request: the certificate's key, and whether it is paired as the request comes in.
struct RemoteCaller: Sendable, Hashable {
    var key: DeviceFingerprint
    var device: RemoteDeviceID?

    @TaskLocal static var current: RemoteCaller?

    var kind: OperationRule.Caller { device == nil ? .anyone : .mac }
}

// The remote API's open connections with the limits on them (docs/remote-protocol.md section 11). One has a place among
// the handshakes until its key is known, then among the strangers' or its device's.
final class RemoteConnections: Sendable {
    struct Limits: Sendable {
        var handshakes = 64
        var handshakesPerAddress = 16
        var devices = 64
        var perDevice = 8
        var strangers = 16
        var strangersPerAddress = 4
    }

    private struct Connection {
        var number: Int
        var channel: any Channel
        var address: String
        var caller: RemoteCaller?
    }

    private struct State {
        var admission: RemoteAdmission
        var connections: [ObjectIdentifier: Connection] = [:]
        var opened = 0
    }

    private let limits: Limits
    private let now: @Sendable () -> Date
    private let state: Shared<State>

    init(_ admission: RemoteAdmission, limits: Limits, now: @escaping @Sendable () -> Date) {
        self.limits = limits
        self.now = now
        state = Shared(State(admission: admission))
    }

    var count: Int { state.withLock { $0.connections.count } }

    // The verify block's question, of a certificate that says it is a device's.
    func admits(_ key: DeviceFingerprint) -> Bool {
        let now = now()
        return state.withLock { $0.admission.admits(key, at: now) }
    }

    // The oldest handshake makes room, so one that opens many can't keep a phone out.
    func open(_ channel: any Channel, from address: String) {
        let closing = state.withLock { state in
            let crowd = Self.crowd(
                state.connections.values.filter { $0.caller == nil }, from: address, limit: limits.handshakes,
                perAddress: limits.handshakesPerAddress)
            let oldest = crowd.min { $0.number < $1.number }
            if let oldest { state.connections[ObjectIdentifier(oldest.channel)] = nil }
            state.opened += 1
            state.connections[ObjectIdentifier(channel)] = Connection(
                number: state.opened, channel: channel, address: address)
            return oldest?.channel
        }
        closing?.close(promise: nil)
    }

    // After the handshake: false when the key was removed meanwhile, or no place is left for it.
    func identify(_ channel: any Channel, as key: DeviceFingerprint) -> Bool {
        let now = now()
        let (isIn, closing) = state.withLock { state -> (Bool, (any Channel)?) in
            guard let connection = state.connections[ObjectIdentifier(channel)], state.admission.admits(key, at: now)
            else { return (false, nil) }
            let device = state.admission.paired[key]
            var closing: (any Channel)?
            if let device {
                let devices = state.connections.values.compactMap { $0.caller?.device }
                guard devices.count < limits.devices, devices.count(where: { $0 == device }) < limits.perDevice else {
                    return (false, nil)
                }
            } else {
                let crowd = Self.crowd(
                    state.connections.values.filter { $0.caller.map { $0.device == nil } ?? false },
                    from: connection.address, limit: limits.strangers, perAddress: limits.strangersPerAddress)
                if !crowd.isEmpty {
                    // Not one whose pairing is under way.
                    let oldest = crowd.filter { connection in
                        !(connection.caller.map { state.admission.isPairing($0.key, at: now) } ?? false)
                    }.min { $0.number < $1.number }
                    guard let oldest else { return (false, nil) }
                    state.connections[ObjectIdentifier(oldest.channel)] = nil
                    closing = oldest.channel
                }
            }
            state.connections[ObjectIdentifier(channel)]?.caller = RemoteCaller(key: key, device: device)
            return (true, closing)
        }
        closing?.close(promise: nil)
        return isIn
    }

    // Those of which one has to go before another fits; none while there is room.
    private static func crowd(
        _ connections: [Connection], from address: String, limit: Int, perAddress: Int
    ) -> [Connection] {
        let neighbours = connections.filter { $0.address == address }
        if neighbours.count >= perAddress { return neighbours }
        return connections.count >= limit ? connections : []
    }

    func close(_ channel: any Channel) {
        state.withLock { _ = $0.connections.removeValue(forKey: ObjectIdentifier(channel)) }
    }

    func caller(on channel: any Channel) -> RemoteCaller? {
        state.withLock { $0.connections[ObjectIdentifier(channel)]?.caller }
    }

    // A device that was removed or paired anew loses its connections, and a key the Mac doesn't know its own once
    // nothing admits it.
    func update(_ change: (inout RemoteAdmission) -> Void) {
        let now = now()
        let closing = state.withLock { state in
            change(&state.admission)
            let admission = state.admission
            var closing: [any Channel] = []
            for (id, connection) in state.connections {
                guard let caller = connection.caller else { continue }
                let device = admission.paired[caller.key]
                if caller.device == nil ? admission.admits(caller.key, at: now) : device == caller.device {
                    state.connections[id]?.caller?.device = device
                } else {
                    state.connections[id] = nil
                    closing.append(connection.channel)
                }
            }
            return closing
        }
        for channel in closing { channel.close(promise: nil) }
    }
}
