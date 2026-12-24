import Foundation
import OSMatesDomain

// Everything osmates-remoted asks for the remote API: devices and admissions from `DeviceAccess`, machines and events
// from their own, each only for a device or a passkey this Mac still knows.
public struct DeviceCalls: DeviceCallService {
    private let access: DeviceAccess
    private let machines: DeviceMachines
    private let events: DeviceEventLog

    public init(access: DeviceAccess, machines: DeviceMachines, events: DeviceEventLog) {
        self.access = access
        self.machines = machines
        self.events = events
    }

    public func answer(_ call: DeviceCall) async throws -> DeviceReply {
        do {
            switch call {
            case .machines(let read, let device):
                try await access.known(device)
                return .machines(try await machines.read(read))
            case .order(let order, let run):
                let (device, ticket) = try await access.take(order, run: run)
                return try await AuditContext.$ticket.withValue(ticket) {
                    .machines(try await machines.perform(order, by: device))
                }
            case .events(let last, let device, let wait):
                if case .mac(let mac) = try await description(for: device) { events.note(mac, for: device) }
                return .events(await events.events(after: last, waiting: wait))
            case .mac(let device): return try await description(for: device)
            default: return try await access.answer(call)
            }
        } catch let refusal as DeviceRefusalReason {
            return .refused(refusal)
        } catch let problem as ServedProblem {
            return .problem(problem)
        }
    }

    private func description(for id: RemoteDeviceID?) async throws -> DeviceReply {
        var device: PairedDevice?
        if let id { device = try await access.known(id) }
        let reply = try await access.answer(.mac(id))
        guard case .mac(var mac) = reply else { return reply }
        mac.capabilities = await machines.capabilities(for: device)
        return .mac(mac)
    }
}
