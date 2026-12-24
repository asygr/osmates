import Foundation
import NIOCore
import OSMatesDomain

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
        // What osmatesd knows a device's connection by.
        var report: UUID?
        var agent: String?
        // Ends a socket in place of the close.
        var removed: (@Sendable () -> Void)?
    }

    private struct State {
        var admission: RemoteAdmission
        var connections: [ObjectIdentifier: Connection] = [:]
        var opened = 0
    }

    private let limits: Limits
    private let now: @Sendable () -> Date
    private let state: Shared<State>
    // Calls are made under the lock, so that osmatesd hears them in their order.
    private let report: @Sendable (DeviceCall) -> Void

    init(
        _ admission: RemoteAdmission, limits: Limits, now: @escaping @Sendable () -> Date,
        report: @escaping @Sendable (DeviceCall) -> Void = { _ in }
    ) {
        self.limits = limits
        self.report = report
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
    func identify(_ channel: any Channel, as tlsKey: DeviceTLSKey) -> Bool {
        let now = now()
        let key = tlsKey.fingerprint
        let (isIn, closing) = state.withLock { state -> (Bool, (any Channel)?) in
            guard let connection = state.connections[ObjectIdentifier(channel)], state.admission.admits(key, at: now)
            else { return (false, nil) }
            let device = state.admission.devices[key]
            var closing: (any Channel)?
            if let device {
                let devices = state.connections.values.compactMap { $0.caller?.device?.id }
                guard devices.count < limits.devices, devices.count(where: { $0 == device.id }) < limits.perDevice
                else { return (false, nil) }
            } else {
                let crowd = Self.crowd(
                    state.connections.values.filter { $0.caller.map { $0.device == nil } ?? false },
                    from: connection.address, limit: limits.strangers, perAddress: limits.strangersPerAddress)
                if !crowd.isEmpty {
                    // Not one whose pairing is under way.
                    let oldest = crowd.filter { connection in
                        !(connection.caller?.key.map { state.admission.isPairing($0.fingerprint, at: now) } ?? false)
                    }.min { $0.number < $1.number }
                    guard let oldest else { return (false, nil) }
                    state.connections[ObjectIdentifier(oldest.channel)] = nil
                    closing = oldest.channel
                }
            }
            state.connections[ObjectIdentifier(channel)]?.caller = RemoteCaller(
                key: tlsKey, device: device, address: connection.address)
            follow(ObjectIdentifier(channel), in: &state)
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
        state.withLock { state in
            let closed = state.connections.removeValue(forKey: ObjectIdentifier(channel))
            if let id = closed?.report { report(.disconnected(id)) }
        }
    }

    // Tells osmatesd of a device's connection when it is one, and when it no longer is.
    private func follow(_ id: ObjectIdentifier, in state: inout State) {
        guard let connection = state.connections[id] else { return }
        if let device = connection.caller?.device, connection.report == nil {
            let number = UUID()
            state.connections[id]?.report = number
            report(.connected(number, device.id, address: connection.address))
        } else if connection.caller?.device == nil, let number = connection.report {
            state.connections[id]?.report = nil
            report(.disconnected(number))
        }
    }

    // An osmatesd that started since knows none of them.
    func reportAll() {
        state.withLock { state in
            for connection in state.connections.values {
                guard let number = connection.report, let device = connection.caller?.device else { continue }
                report(.connected(number, device.id, address: connection.address))
            }
        }
    }

    func endAll() {
        let channels = state.withLock { state in
            for id in Array(state.connections.keys) {
                if let number = state.connections[id]?.report { report(.disconnected(number)) }
                state.connections[id]?.report = nil
            }
            return state.connections.values.map(\.channel)
        }
        for channel in channels { channel.close(promise: nil) }
    }

    // The app's and the system's versions as the device's last requests had them.
    func note(_ agent: UserAgentField, on channel: any Channel) {
        let id = ObjectIdentifier(channel)
        state.withLock { state in
            guard let connection = state.connections[id], let device = connection.caller?.device,
                connection.agent != agent.text
            else { return }
            state.connections[id]?.agent = agent.text
            report(.uses(device.id, appVersion: agent.app, systemVersion: agent.system))
        }
    }

    func caller(on channel: any Channel) -> RemoteCaller? {
        state.withLock { $0.connections[ObjectIdentifier(channel)]?.caller }
    }

    // Ends the connection of a device that is removed from here on. False when it was already, or the connection closed.
    func whenRemoved(_ channel: any Channel, _ end: @escaping @Sendable () -> Void) -> Bool {
        state.withLock { state in
            guard state.connections[ObjectIdentifier(channel)]?.caller?.device != nil else { return false }
            state.connections[ObjectIdentifier(channel)]?.removed = end
            return true
        }
    }

    // A device that was removed loses its connections, and a key the Mac doesn't know its own once nothing admits it.
    // Each gets the answer it waits for first, such as that to its own removal.
    func update(_ change: (inout RemoteAdmission) -> Void) {
        let now = now()
        let closing = state.withLock { state in
            change(&state.admission)
            let admission = state.admission
            var closing: [Connection] = []
            for (id, connection) in state.connections {
                guard let caller = connection.caller, let key = caller.key else { continue }
                let device = admission.devices[key.fingerprint]
                state.connections[id]?.caller?.device = device
                follow(id, in: &state)
                if device == nil, caller.device != nil || !admission.admits(key.fingerprint, at: now) {
                    closing.append(connection)
                }
            }
            return closing
        }
        for connection in closing {
            if let removed = connection.removed {
                removed()
            } else {
                connection.channel.triggerUserOutboundEvent(RemoteConnectionHandler.CloseAfterAnswer(), promise: nil)
            }
        }
    }
}
