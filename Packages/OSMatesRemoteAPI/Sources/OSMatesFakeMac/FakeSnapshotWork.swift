import Foundation
import OSMatesRemoteAPI
import OSMatesRemoteProtocol
import OpenAPIRuntime

// Snapshots, settings, activity and undoing an agent's session.
extension FakeAPI {
    func snapshot(_ id: String, of machineID: String) throws -> Components.Schemas.Snapshot {
        guard let snapshot = state.withLock({ $0.contents.snapshots[machineID]?.first { $0.id == id } }) else {
            throw ProblemError(404, .noSuchSnapshot, "This snapshot isn’t there any more.")
        }
        return snapshot
    }

    private func changeSnapshot(
        _ id: String, of machineID: String, _ body: (inout Components.Schemas.Snapshot) -> Void
    ) throws -> Components.Schemas.Snapshot {
        _ = try machine(machineID)
        let changed = state.withLock { state -> Components.Schemas.Snapshot? in
            var snapshots = state.contents.snapshots[machineID] ?? []
            guard let index = snapshots.firstIndex(where: { $0.id == id }) else { return nil }
            body(&snapshots[index])
            state.contents.snapshots[machineID] = snapshots
            return snapshots[index]
        }
        guard let changed else { throw ProblemError(404, .noSuchSnapshot, "This snapshot isn’t there any more.") }
        events.publish(.init(.machineChanged), .init(machineId: machineID, changed: [.init(.snapshots)]))
        return changed
    }

    private func checkSnapshotName(_ name: String?, in machineID: String, besides id: String? = nil) throws {
        guard let name else { return }
        let isTaken = state.withLock { state in
            state.contents.snapshots[machineID]?.contains { $0.name == name && $0.id != id } == true
        }
        guard !isTaken else {
            throw ProblemError(409, .snapshotNameInUse, "There is already a snapshot called “\(name)”.")
        }
    }

    private static func isOn(_ machine: Components.Schemas.Machine) -> Bool {
        machine.summary.state.known == .running || machine.summary.state.known == .paused
    }

    private static func savesFirst(_ machine: Components.Schemas.Machine) -> Components.Schemas.SavedFirst {
        .init(isOn(machine) ? .diskAndMemory : .disk)
    }

    public func listSnapshots(_ input: Operations.ListSnapshots.Input) async throws -> Operations.ListSnapshots.Output {
        let machine = try machine(input.path.machineId)
        let snapshots = state.withLock { $0.contents.snapshots[machine.summary.id] ?? [] }
        let (page, next) = try Self.page(snapshots, input.query.limit, input.query.cursor) { $0.id }
        return .ok(
            .init(
                body: .json(
                    .init(
                        items: page, nextCursor: next, savesFirst: Self.savesFirst(machine),
                        turnsOff: Self.isOn(machine)))))
    }

    public func getSnapshot(_ input: Operations.GetSnapshot.Input) async throws -> Operations.GetSnapshot.Output {
        .ok(.init(body: .json(try snapshot(input.path.snapshotId, of: input.path.machineId))))
    }

    public func getSnapshotPicture(_ input: Operations.GetSnapshotPicture.Input) async throws
        -> Operations.GetSnapshotPicture.Output
    {
        let snapshot = try snapshot(input.path.snapshotId, of: input.path.machineId)
        let picture = state.withLock { state in
            state.contents.snapshotPictures[snapshot.id] ?? state.contents.pictures[input.path.machineId]
        }
        guard snapshot.hasPicture, let picture else {
            throw ProblemError(404, .noPicture, "There is no picture of this snapshot.")
        }
        let tag = "\"\(snapshot.id)-\(picture.version)\""
        if input.headers.ifNoneMatch == tag { return .notModified(.init()) }
        return .ok(.init(headers: .init(eTag: tag), body: .png(HTTPBody(picture.png))))
    }

    public func takeSnapshot(_ input: Operations.TakeSnapshot.Input) async throws -> Operations.TakeSnapshot.Output {
        guard case .json(let request) = input.body else { throw ProblemError(400, .invalidRequest, "No contents.") }
        let id = input.path.machineId
        try machine(id, for: request.includesMemory ? .takeSnapshot : .takeSnapshotWithoutMemory)
        try checkSnapshotName(request.name, in: id)
        let now = now()
        let job = begin(
            .init(
                kind: .snapshot, title: "Taking a Snapshot", machineID: id,
                steps: [Self.step(.saving, bytes: request.includesMemory ? 12 << 30 : nil)], canCancel: true,
                step: (.takeSnapshot, .tookSnapshot))
        ) { contents, result in
            let snapshot = contents.addSnapshot(
                to: id, name: request.name, title: request.name ?? "Snapshot", at: now,
                contents: request.includesMemory ? .diskAndMemory : .disk, origin: .person)
            result.snapshotId = snapshot
        }
        return .accepted(Self.started(job))
    }

    public func updateSnapshot(_ input: Operations.UpdateSnapshot.Input) async throws
        -> Operations.UpdateSnapshot.Output
    {
        guard case .applicationMergePatchJson(let patch) = input.body else {
            throw ProblemError(400, .invalidRequest, "No name.")
        }
        let (machineID, id) = (input.path.machineId, input.path.snapshotId)
        try checkSnapshotName(patch.name, in: machineID, besides: id)
        let snapshot = try changeSnapshot(id, of: machineID) {
            guard let name = patch.name else { return }
            $0.name = name
            $0.title = name
        }
        return .ok(.init(body: .json(snapshot)))
    }

    public func keepSnapshot(_ input: Operations.KeepSnapshot.Input) async throws -> Operations.KeepSnapshot.Output {
        let snapshot = try changeSnapshot(input.path.snapshotId, of: input.path.machineId) { $0.isKept = true }
        return .ok(.init(body: .json(snapshot)))
    }

    public func releaseSnapshot(_ input: Operations.ReleaseSnapshot.Input) async throws
        -> Operations.ReleaseSnapshot.Output
    {
        let snapshot = try changeSnapshot(input.path.snapshotId, of: input.path.machineId) { $0.isKept = false }
        return .ok(.init(body: .json(snapshot)))
    }

    public func deleteSnapshot(_ input: Operations.DeleteSnapshot.Input) async throws
        -> Operations.DeleteSnapshot.Output
    {
        let (machineID, id) = (input.path.machineId, input.path.snapshotId)
        try machine(machineID, for: .deleteSnapshot)
        _ = try snapshot(id, of: machineID)
        let job = begin(
            .init(kind: .deleteSnapshot, title: "Deleting a Snapshot", machineID: machineID)
        ) { contents, _ in
            contents.snapshots[machineID]?.removeAll { $0.id == id }
            if contents.undo[machineID]?.snapshotId == id { contents.undo[machineID] = nil }
        }
        return .accepted(Self.started(job))
    }

    public func revertSnapshot(_ input: Operations.RevertSnapshot.Input) async throws
        -> Operations.RevertSnapshot.Output
    {
        guard case .json(let request) = input.body else { throw ProblemError(400, .invalidRequest, "No savesFirst.") }
        let id = input.path.machineId
        let machine = try machine(id, for: .revert)
        let snapshot = try snapshot(input.path.snapshotId, of: id)
        guard request.savesFirst == Self.savesFirst(machine) else {
            throw ProblemError(409, .changedSinceShown, "What is saved first changed since you were asked.")
        }
        let job = goBack(
            .revert, "Reverting", machine, to: snapshot,
            for: .init(kind: .init(.beforeReverting), subject: snapshot.title),
            as: .reverted)
        return .accepted(Self.started(job))
    }

    // The run there is ends. The machine goes on from the snapshot's memory, or starts from its disk if it was on.
    private func goBack(
        _ kind: JobKind, _ title: String, _ machine: Components.Schemas.Machine,
        to snapshot: Components.Schemas.Snapshot, for occasion: Components.Schemas.SnapshotOccasion,
        as event: Components.Schemas.ActivityStep.EventPayload.Value1Payload
    ) -> Components.Schemas.Job {
        let now = now()
        let id = machine.summary.id
        let isOn = Self.isOn(machine)
        let runs = isOn || snapshot.contents.known == .diskAndMemory
        let steps = [Self.step(.saving), Self.step(.copying)] + (runs ? [Self.step(.startingSystem)] : [])
        return begin(
            .init(
                kind: kind, title: title, machineID: id, steps: steps, step: (.revert, event))
        ) { contents, result in
            result.savedSnapshotId = contents.addSnapshot(
                to: id, name: nil, title: occasion.kind.text, occasion: occasion, at: now,
                contents: isOn ? .diskAndMemory : .disk, origin: .beforeRevert)
            result.snapshotId = snapshot.id
            contents.change(id) {
                $0.summary.state = .init(runs ? .running : .off)
                $0.summary.agent = nil
            }
        }
    }

    // MARK: - Agent

    public func endAgentSession(_ input: Operations.EndAgentSession.Input) async throws
        -> Operations.EndAgentSession.Output
    {
        _ = try machine(input.path.machineId)
        change(input.path.machineId) { $0.summary.agent = nil }
        return .noContent
    }

    private func undo(of machineID: String) throws -> Components.Schemas.SessionUndo {
        let machine = try machine(machineID)
        guard var undo = state.withLock({ $0.contents.undo[machineID] }) else {
            throw ProblemError(404, .nothingToUndo, "There is no agent session to undo.")
        }
        undo.turnsOff = Self.isOn(machine)
        undo.savesFirst = Self.savesFirst(machine)
        return undo
    }

    public func getSessionUndo(_ input: Operations.GetSessionUndo.Input) async throws
        -> Operations.GetSessionUndo.Output
    {
        .ok(.init(body: .json(try undo(of: input.path.machineId))))
    }

    public func undoAgentSession(_ input: Operations.UndoAgentSession.Input) async throws
        -> Operations.UndoAgentSession.Output
    {
        let id = input.path.machineId
        let undo = try undo(of: id)
        guard case .json(let body) = input.body, body.snapshotId == undo.snapshotId else {
            throw ProblemError(409, .changedSinceShown, "A newer session began.")
        }
        let machine = try machine(id, for: .undoSession)
        let snapshot = try snapshot(undo.snapshotId, of: id)
        let job = goBack(
            .undo, "Undoing \(undo.agent)’s Session", machine, to: snapshot,
            for: .init(kind: .init(.beforeUndoingSession), subject: undo.agent), as: .undidSession)
        state.withLock { $0.contents.undo[id] = nil }
        return .accepted(Self.started(job))
    }

    public func listActivity(_ input: Operations.ListActivity.Input) async throws -> Operations.ListActivity.Output {
        let machine = try machine(input.path.machineId)
        let steps = state.withLock { $0.contents.activity[machine.summary.id] ?? [] }
            .filter { input.query.actor == nil || $0.actor.kind == input.query.actor }
            .filter { input.query.sessionId == nil || $0.sessionId == input.query.sessionId }
        let (page, next) = try Self.page(steps, input.query.limit, input.query.cursor) { $0.id }
        return .ok(.init(body: .json(.init(items: page, nextCursor: next))))
    }

    // MARK: - Settings

    private func settings(
        of machineID: String, ifMatch tag: String? = nil, for kind: ActionKind = .changeSettings,
        _ body: (inout Components.Schemas.Settings) throws -> Void = { _ in }
    ) throws -> (value: Components.Schemas.Settings, tag: String) {
        let machine = tag == nil ? try machine(machineID) : try machine(machineID, for: kind)
        return try state.withLock { state in
            let version = state.settingsVersions[machineID] ?? 0
            guard tag == nil || tag == "\"s\(version)\"" else {
                throw ProblemError(412, .changedSinceShown, "The settings changed since you opened them.")
            }
            let stored =
                state.contents.settings[machineID]
                ?? .init(name: .init(value: machine.summary.name, editing: FakeContents.anyTime))
            guard tag != nil else { return (state.contents.editable(stored, of: machine), "\"s\(version)\"") }
            var settings = stored
            try body(&settings)
            state.contents.settings[machineID] = settings
            state.settingsVersions[machineID] = version + 1
            state.contents.change(machineID) {
                $0.summary.name = settings.name.value
                if let count = settings.cpuCount { $0.summary.cpuCount = Int(count.value) }
                if let bytes = settings.memoryBytes { $0.summary.memoryBytes = bytes.value }
            }
            if state.contents.pace != nil { state.contents.updateActions() }
            return (state.contents.editable(settings, of: machine), "\"s\(version + 1)\"")
        }
    }

    public func getSettings(_ input: Operations.GetSettings.Input) async throws -> Operations.GetSettings.Output {
        let (settings, tag) = try settings(of: input.path.machineId)
        return .ok(.init(headers: .init(eTag: tag), body: .json(settings)))
    }

    public func updateSettings(_ input: Operations.UpdateSettings.Input) async throws
        -> Operations.UpdateSettings.Output
    {
        guard case .applicationMergePatchJson(let patch) = input.body else {
            throw ProblemError(400, .invalidRequest, "No settings.")
        }
        let id = input.path.machineId
        let machine = try machine(id)
        let isOff = machine.summary.state.known == .off || machine.summary.state.known == .failed
        if patch.cpuCount != nil || patch.memoryBytes != nil || patch.displayCount != nil, !isOff {
            throw ProblemError(409, .settingNeedsMachineOff, "Shut down “\(machine.summary.name)” to change this.")
        }
        if patch.startsAtLogin != nil || patch.sound != nil { try self.machine(id, for: .changeSettings) }
        if let name = patch.name, name != machine.summary.name { try checkName(name) }
        let (settings, tag) = try settings(of: id, ifMatch: input.headers.ifMatch) { settings in
            if let name = patch.name { settings.name.value = name }
            if let starts = patch.startsAtLogin { settings.startsAtLogin?.value = starts }
            if let count = patch.cpuCount { settings.cpuCount?.value = Int64(count) }
            if let bytes = patch.memoryBytes { settings.memoryBytes?.value = bytes }
            if let count = patch.displayCount { settings.displayCount?.value = Int64(count) }
            if let sound = patch.sound { settings.sound?.value = sound }
        }
        events.publish(
            .init(.machineChanged), .init(machineId: id, changed: [.init(.summary), .init(.settings)]))
        return .ok(.init(headers: .init(eTag: tag), body: .json(settings)))
    }

    public func changeNetwork(_ input: Operations.ChangeNetwork.Input) async throws -> Operations.ChangeNetwork.Output {
        guard case .json(let change) = input.body else { throw ProblemError(400, .invalidRequest, "No network.") }
        let id = input.path.machineId
        let (settings, tag) = try settings(of: id, ifMatch: input.headers.ifMatch, for: .changeNetwork) { settings in
            if let network = change.network { settings.network?.value = network }
            if let access = change.internetAccess { settings.internetAccess?.value = access }
        }
        events.publish(.init(.machineChanged), .init(machineId: id, changed: [.init(.settings)]))
        return .ok(.init(headers: .init(eTag: tag), body: .json(settings)))
    }

    public func growDisk(_ input: Operations.GrowDisk.Input) async throws -> Operations.GrowDisk.Output {
        guard case .json(let request) = input.body else { throw ProblemError(400, .invalidRequest, "No size.") }
        let id = input.path.machineId
        let machine = try machine(id, for: .growDisk)
        guard request.diskBytes > machine.summary.diskBytes ?? 0 else {
            throw ProblemError(
                400, .invalidRequest, "A disk can’t be made smaller.",
                errors: [.init(pointer: "/diskBytes", detail: "A disk only grows.")])
        }
        let job = begin(
            .init(
                kind: .growDisk, title: "Making the Disk Larger", machineID: id,
                step: (.changeSettings, .grewDisk))
        ) { contents, _ in
            contents.change(id) { $0.summary.diskBytes = request.diskBytes }
            contents.settings[id]?.diskBytes?.value = request.diskBytes
            contents.usage[id]?.diskBytes = request.diskBytes
        }
        return .accepted(Self.started(job))
    }
}

extension FakeContents {
    public static let anyTime = Schemas.Editable(changes: .init(.anyTime), isEditable: true)
    public static let whileOff = Schemas.Editable(changes: .init(.whileOff), isEditable: true)

    // The settings of a machine as OSMates makes it.
    public static func usualSettings(name: String, cpuCount: Int, memoryBytes: Int64, diskBytes: Int64)
        -> Schemas.Settings
    {
        let gib = Int64(1) << 30
        return .init(
            name: .init(value: name, editing: anyTime), startsAtLogin: .init(value: false, editing: anyTime),
            cpuCount: .init(
                value: Int64(cpuCount), range: .init(minimum: 1, maximum: 12, step: 1, _default: 4), editing: whileOff),
            memoryBytes: .init(
                value: memoryBytes, range: .init(minimum: 2 * gib, maximum: 48 * gib, step: gib, _default: 8 * gib),
                editing: whileOff),
            diskBytes: .init(
                value: diskBytes,
                range: .init(minimum: diskBytes, maximum: 1024 * gib, step: 16 * gib, _default: diskBytes),
                editing: whileOff),
            displayCount: .init(
                value: 1, range: .init(minimum: 1, maximum: 4, step: 1, _default: 1), editing: whileOff),
            network: .init(
                value: "nat",
                choices: [
                    .init(value: "nat", kind: .init(.sharedWithMac), title: "Shared With the Mac"),
                    .init(value: "vpn-compatible", kind: .init(.vpnCompatible), title: "VPN Compatible"),
                    .init(value: "shared:lab", kind: .init(.network), name: "lab", title: "lab"),
                    .init(
                        value: "host-only:tests", kind: .init(.hostOnlyNetwork), name: "tests",
                        title: "tests, Without the Internet"),
                ], editing: whileOff),
            internetAccess: .init(
                value: "open",
                choices: [
                    .init(value: "open", kind: .init(.everything), title: "Everything"),
                    .init(value: "allowlist", kind: .init(.allowedSites), title: "Allowed Sites"),
                    .init(value: "blocked", kind: .init(.nothing), title: "Nothing"),
                ], editing: whileOff),
            sound: .init(value: true, editing: anyTime))
    }

    mutating func addSnapshot(
        to machineID: String, name: String?, title: String, occasion: Schemas.SnapshotOccasion? = nil, at time: Date,
        contents: Schemas.Snapshot.ContentsPayload.Value1Payload, origin: Schemas.Snapshot.OriginPayload.Value1Payload
    ) -> String {
        snapshotCount += 1
        let id = "taken\(snapshotCount)"
        snapshots[machineID, default: []].insert(
            .init(
                id: id, name: name, title: title, occasion: occasion, createdAt: time, contents: .init(contents),
                origin: .init(origin),
                isKept: false, hasPicture: pictures[machineID] != nil, reclaimableBytes: 1 << 30), at: 0)
        return id
    }
}
