import Foundation
import OSMatesDomain

// Files on their way between devices and machines. The guest's agent keeps nothing between two pieces, so a transfer is
// what this Mac remembers of it (ADR-0276).
public actor DeviceFiles {
    private struct Transfer {
        var device: RemoteDeviceID
        var machine: FoundMachine
        var home: HomePlace
        var way: Way
        var lastUsed = ContinuousClock.now
    }

    private enum Way {
        case download(DeviceDownload)
        case upload(name: String, run: UUID, written: UInt64)
    }

    static let mostPerDevice = 16

    private let access: DeviceAccess
    private let machines: DeviceMachines
    // A helper that went, or a client that stopped reading, leaves one behind.
    private let idleEnd: Duration
    private var transfers: [UUID: Transfer] = [:]
    private var sweep: Task<Void, Never>?

    init(access: DeviceAccess, machines: DeviceMachines, idleEnd: Duration = .seconds(90)) {
        self.access = access
        self.machines = machines
        self.idleEnd = idleEnd
    }

    func answer(_ call: DeviceFileCall, by device: RemoteDeviceID) async throws -> DeviceFileReply {
        switch call {
        case .openDownload(let place, let run): return .download(try await openDownload(place, by: device, run: run))
        case .read(let id, let offset, let length):
            return .data(try await read(id, by: device, offset: offset, length: length))
        case .openUpload(let place, let name, let size, let run):
            return .upload(try await openUpload(place, name: name, size: size, by: device, run: run))
        case .write(let id, let offset, let data): try await write(id, by: device, offset: offset, data: data)
        case .finish(let id): return .file(try await finish(id, by: device))
        case .close(let id): await close(id, by: device)
        }
        return .done
    }

    private func admit(_ operation: String, _ place: DeviceFileCall.Place, by device: RemoteDeviceID, run: UUID)
        async throws
    {
        guard try await access.take(operation, of: place.machine, run: run).device.id == device else {
            throw DeviceRefusalReason.notAdmitted
        }
        _ = try await access.paired(device)
        guard transfers.values.count(where: { $0.device == device }) < Self.mostPerDevice else {
            throw ServedProblem(.machineBusy, "Too many files are on their way already.", kind: .temporary)
        }
    }

    private func openDownload(_ place: DeviceFileCall.Place, by device: RemoteDeviceID, run: UUID) async throws
        -> DeviceDownload
    {
        try await admit("downloadFile", place, by: device, run: run)
        let name = place.path.split(separator: "/").last.map(String.init) ?? ""
        await access.note(["direction": "toDevice", "name": AuditValue(name)], run: run)
        let (machine, home) = try await machines.home(place, for: .getFiles)
        // Its size and version, and the guest's refusal while the request can still answer with it.
        guard
            case .chunk(let chunk) = try await machines.ask(
                .read(home, offset: 0, length: 1, version: nil), of: machine)
        else { throw Self.misfit }
        await access.note(["size": AuditValue(chunk.size)], run: run)
        let download = DeviceDownload(id: UUID(), name: name, size: chunk.size, version: chunk.version)
        transfers[download.id] = Transfer(device: device, machine: machine, home: home, way: .download(download))
        followIdle()
        return download
    }

    private func openUpload(
        _ place: DeviceFileCall.Place, name: String, size: UInt64?, by device: RemoteDeviceID, run: UUID
    ) async throws -> UUID {
        try await admit("uploadFile", place, by: device, run: run)
        await access.note(["direction": "toMachine", "name": AuditValue(name)], run: run)
        let (machine, home) = try await machines.home(place, for: .sendFiles)
        let id = UUID()
        _ = try await machines.ask(
            .write(home, upload: Self.part(id), offset: 0, data: Data(), begins: true, size: size), of: machine)
        transfers[id] = Transfer(
            device: device, machine: machine, home: home, way: .upload(name: name, run: run, written: 0))
        followIdle()
        return id
    }

    private func transfer(_ id: UUID, by device: RemoteDeviceID) async throws -> Transfer {
        _ = try await access.paired(device)
        guard var transfer = transfers[id], transfer.device == device else { throw DeviceRefusalReason.notAdmitted }
        transfer.lastUsed = .now
        transfers[id] = transfer
        return transfer
    }

    private func read(_ id: UUID, by device: RemoteDeviceID, offset: UInt64, length: Int) async throws -> Data {
        let transfer = try await transfer(id, by: device)
        guard case .download(let download) = transfer.way, (1...HomeFileRequest.maximumChunk).contains(length) else {
            throw DeviceRefusalReason.notAdmitted
        }
        let request = HomeFileRequest.read(
            transfer.home, offset: offset, length: length, version: download.version)
        guard case .chunk(let chunk) = try await machines.ask(request, of: transfer.machine) else { throw Self.misfit }
        return chunk.data
    }

    private func write(_ id: UUID, by device: RemoteDeviceID, offset: UInt64, data: Data) async throws {
        let transfer = try await transfer(id, by: device)
        guard case .upload(let name, let run, offset) = transfer.way else { throw DeviceRefusalReason.notAdmitted }
        _ = try await machines.ask(
            .write(transfer.home, upload: Self.part(id), offset: offset, data: data, begins: false, size: nil),
            of: transfer.machine)
        transfers[id]?.way = .upload(name: name, run: run, written: offset + UInt64(data.count))
        transfers[id]?.lastUsed = .now
    }

    private func finish(_ id: UUID, by device: RemoteDeviceID) async throws -> HomeFile {
        let transfer = try await transfer(id, by: device)
        guard case .upload(let name, let run, let written) = transfer.way else {
            throw DeviceRefusalReason.notAdmitted
        }
        guard
            case .file(let file) = try await machines.ask(
                .finish(transfer.home, upload: Self.part(id), name: name), of: transfer.machine)
        else { throw Self.misfit }
        transfers[id] = nil
        await access.note(["name": AuditValue(file.name), "size": AuditValue(written)], run: run)
        return file
    }

    private func close(_ id: UUID, by device: RemoteDeviceID) async {
        guard transfers[id]?.device == device else { return }
        await end(id)
    }

    private func end(_ id: UUID) async {
        guard let transfer = transfers.removeValue(forKey: id), case .upload = transfer.way else { return }
        // The agent sweeps what a machine that went down keeps of it.
        _ = try? await machines.ask(.discard(transfer.home, upload: Self.part(id)), of: transfer.machine)
    }

    func closeAll(of device: RemoteDeviceID? = nil) async {
        for (id, transfer) in transfers where device == nil || transfer.device == device { await end(id) }
    }

    private func followIdle() {
        guard sweep == nil else { return }
        sweep = Task { [weak self, idleEnd] in
            while true {
                try? await Task.sleep(for: idleEnd / 3)
                guard await self?.endIdle() == true else { return }
            }
        }
    }

    private func endIdle() async -> Bool {
        let now = ContinuousClock.now
        for (id, transfer) in transfers where now - transfer.lastUsed > idleEnd { await end(id) }
        guard transfers.isEmpty else { return true }
        sweep = nil
        return false
    }

    private static func part(_ id: UUID) -> String {
        id.uuidString.replacing("-", with: "").lowercased()
    }

    private static let misfit = ServedProblem(.internalError, "The machine gave an answer that doesn’t fit.")
}
