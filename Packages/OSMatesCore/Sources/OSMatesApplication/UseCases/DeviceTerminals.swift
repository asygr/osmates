import Foundation
import OSMatesDomain

// The devices' SSH connections: their keys in machines' accounts, who has how many, and their lines in the trail
// (ADR-0276). The bytes pass the helper and never osmatesd.
public actor DeviceTerminals {
    private struct Open {
        var device: DeviceReference
        // Nil until its start is in the trail.
        var detail: [String: AuditValue]?
    }

    static let mostPerDevice = 4

    private let access: DeviceAccess
    private let machines: DeviceMachines
    private let audit: any AuditRecorder
    private var open: [UUID: Open] = [:]
    // Those being taken out, and whether another was asked for meanwhile.
    private var removing: [DeviceTerminalKey: Bool] = [:]

    init(access: DeviceAccess, machines: DeviceMachines, audit: any AuditRecorder) {
        self.access = access
        self.machines = machines
        self.audit = audit
    }

    func openTerminal(in machine: String, key line: String, run: UUID) async throws -> (DeviceTerminal, FileHandle) {
        let run = try await access.take("openTerminal", of: machine, run: run)
        let device = try await access.paired(run.device.id).reference
        let key = try Self.key(line)
        // Before the first wait, so that two at once never make a fifth.
        let id = UUID()
        guard open.values.count(where: { $0.device.id == device.id }) < Self.mostPerDevice else {
            throw ServedProblem(
                .tooManyTerminals, "This device has \(Self.mostPerDevice) terminals open already. Close one first.")
        }
        open[id] = Open(device: device)
        do {
            let (found, user) = try await machines.terminalMachine(machine)
            let place = DeviceTerminalKey(device: device.id, machine: found.id, user: user)
            // Known before it is there, so that a stop in between leaves none behind.
            try await access.keep(place)
            let (stream, hostKeys, hostName) = try await machines.openTerminal(
                in: found, as: user, key: key, comment: device.id.rawValue)
            guard await access.isPaired(device.id) else {
                try? stream.close()
                await takeOut(place)
                throw DeviceRefusalReason.notPaired
            }
            let detail: [String: AuditValue] = [
                "route": "/v1/machines/{machineId}/terminals", "terminal": AuditValue(id.uuidString),
                "address": AuditValue(run.address), "machineID": AuditValue(found.id.description),
                "machineName": AuditValue(found.name), "account": AuditValue(user),
                "key": AuditValue(key.fingerprint),
            ]
            open[id]?.detail = detail
            await audit.session(AuditActor(device: device), opened: true, detail: detail)
            return (
                DeviceTerminal(
                    id: id, userName: user, hostName: hostName, hostKeys: hostKeys.map(\.line)), stream
            )
        } catch {
            open[id] = nil
            throw error
        }
    }

    private static func key(_ line: String) throws -> SSHPublicKey {
        // Options stand before the type, which is then not one of the types.
        guard line.utf8.count <= 512, let key = try? SSHPublicKey(line: line), key.type == "ecdsa-sha2-nistp256" else {
            throw ServedProblem.wrong([
                .init("/publicKey", "This isn’t an ecdsa-sha2-nistp256 key on one line in OpenSSH’s format.")
            ])
        }
        return key
    }

    func closed(_ id: UUID) async {
        guard let ended = open.removeValue(forKey: id), let detail = ended.detail else { return }
        await audit.session(AuditActor(device: ended.device), opened: false, detail: detail)
    }

    func closeAll() async {
        for id in open.keys { await closed(id) }
    }

    // MARK: - Keys of removed devices

    // At once in the machines that run. One that is off keeps the line until it runs again.
    public func removeLeftovers(in machine: VirtualMachineID? = nil) async {
        for key in await access.leftoverKeys() where machine == nil || key.machine == machine { await takeOut(key) }
    }

    private func takeOut(_ key: DeviceTerminalKey) async {
        guard removing[key] == nil else {
            // The one under way may fail for what has just changed, such as a machine that runs again.
            removing[key] = true
            return
        }
        defer { removing[key] = nil }
        repeat {
            removing[key] = false
            guard
                (try? await machines.service.removeSSHKeys(
                    commented: key.device.rawValue, of: key.user, in: key.machine)) != nil
            else { continue }
            // Paired anew meanwhile, it opens one again and puts its key back.
            if !(await access.isPaired(key.device)) { try? await access.forget(key) }
            return
        } while removing[key] == true
    }
}

// Follows the machines for those that run again.
extension DeviceTerminals: MachineEventSink {
    public nonisolated func note(_ event: VirtualMachineEvent) {
        guard case .agentConnected = event.kind else { return }
        Task { await removeLeftovers(in: event.machine) }
    }
}
