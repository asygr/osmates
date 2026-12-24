import Foundation
import OSMatesDomain

// Everything osmates-remoted asks for the remote API: devices and admissions from `DeviceAccess`, machines, files,
// terminals and events from their own, each only for a device or a passkey this Mac still knows.
public struct DeviceCalls: DeviceCallService, DeviceTerminalOpener {
    private let access: DeviceAccess
    private let machines: DeviceMachines
    private let events: DeviceEventLog
    private let files: DeviceFiles
    // Hears of machines that run again, for the keys of removed devices.
    public let terminals: DeviceTerminals

    public init(access: DeviceAccess, machines: DeviceMachines, events: DeviceEventLog) {
        self.access = access
        self.machines = machines
        self.events = events
        files = DeviceFiles(access: access, machines: machines)
        terminals = DeviceTerminals(access: access, machines: machines, audit: access.audit)
        access.whenRemoved { [files, terminals] device in
            Task {
                await files.closeAll(of: device)
                await terminals.removeLeftovers()
            }
        }
        access.whenStopped { [files, terminals] in
            Task {
                await files.closeAll()
                await terminals.closeAll()
            }
        }
    }

    public func answer(_ call: DeviceCall) async throws -> DeviceReply {
        try await refusing {
            switch call {
            case .machines(let read, let device):
                try await access.known(device)
                return .machines(try await machines.read(read))
            case .order(let order, let run): return .machines(try await carryOut(order, run: run))
            case .files(let call, let device): return .files(try await files.answer(call, by: device))
            case .terminalClosed(let id):
                await terminals.closed(id)
                return .done
            case .events(let last, let device, let wait):
                if case .mac(let mac) = try await description(for: device) { events.note(mac, for: device) }
                return .events(await events.events(after: last, waiting: wait))
            case .mac(let device): return try await description(for: device)
            default: return try await access.answer(call)
            }
        }
    }

    public func openTerminal(in machine: String, key: String, run: UUID) async throws -> (DeviceReply, FileHandle?) {
        do {
            let (terminal, stream) = try await terminals.openTerminal(in: machine, key: key, run: run)
            return (.terminal(terminal), stream)
        } catch let refusal as DeviceRefusalReason {
            return (.refused(refusal), nil)
        } catch let problem as ServedProblem {
            return (.problem(problem), nil)
        }
    }

    private func refusing(_ body: () async throws -> DeviceReply) async throws -> DeviceReply {
        do {
            return try await body()
        } catch let refusal as DeviceRefusalReason {
            return .refused(refusal)
        } catch let problem as ServedProblem {
            return .problem(problem)
        }
    }

    private func carryOut(_ order: MachineOrder, run: UUID) async throws -> MachineAnswer {
        let (device, ticket) = try await access.take(order, run: run)
        if case .writeClipboard(_, let text) = order {
            await access.note(["direction": "toMachine", "size": AuditValue(text.utf8.count)], run: run)
        }
        let answer = try await AuditContext.$ticket.withValue(ticket) {
            try await machines.perform(order, by: device)
        }
        if case .readClipboard = order, case .text(let text) = answer {
            await access.note(["direction": "toDevice", "size": AuditValue(text.utf8.count)], run: run)
        }
        return answer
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
