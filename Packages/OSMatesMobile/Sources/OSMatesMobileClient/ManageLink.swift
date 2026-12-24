import Foundation
import OSMatesMobileApplication
import OSMatesMobileDomain
import OSMatesRemoteAPI
import OSMatesRemoteProtocol
import OpenAPIRuntime

extension OrderKey {
    var field: String { "\"\(id.uuidString.lowercased())\"" }
}

// Creating, changing and deleting machines.
extension RemoteMacLink {
    // Every page of a list, up to the most this app reads.
    private func pages<Item>(
        _ read: (String?) async throws -> (items: [Item], next: String?)
    ) async throws(MacFailure) -> [Item] {
        var items: [Item] = []
        var cursor: String?
        for _ in 0..<Self.mostPages {
            let page = try await call { [cursor] in try await read(cursor) }
            items += page.items
            cursor = page.next
            if cursor == nil { break }
        }
        return items
    }

    public func jobs() async throws(MacFailure) -> [MacJob] {
        try await pages { cursor in
            let page = try await client.listJobs(query: .init(limit: Self.pageLimit, cursor: cursor)).ok.body.json
            return (page.items.map(MacJob.init), page.nextCursor)
        }
    }

    public func job(_ id: String) async throws(MacFailure) -> MacJob {
        MacJob(try await call { try await client.getJob(path: .init(jobId: id)).ok.body.json })
    }

    public func creations() async throws(MacFailure) -> [Creation] {
        try await pages { cursor in
            let page = try await client.listCreations(query: .init(limit: Self.pageLimit, cursor: cursor))
                .ok.body.json
            return (page.items.map(Creation.init), page.nextCursor)
        }
    }

    public func systems() async throws(MacFailure) -> [CatalogSystem] {
        try await pages { cursor in
            let page = try await client.listSystems(query: .init(limit: Self.pageLimit, cursor: cursor)).ok.body.json
            return (page.items.map(CatalogSystem.init), page.nextCursor)
        }
    }

    public func estimate(of systemID: String, diskBytes: Int64?) async throws(MacFailure) -> SpaceEstimate {
        let estimate = try await call {
            try await client.estimateMachine(path: .init(systemId: systemID), query: .init(diskBytes: diskBytes))
                .ok.body.json
        }
        return SpaceEstimate(
            neededBytes: estimate.neededBytes, availableBytes: estimate.availableBytes,
            downloadBytes: estimate.downloadBytes)
    }

    // MARK: - Snapshots

    public func snapshots(of machineID: String) async throws(MacFailure) -> SnapshotList {
        var list = SnapshotList([])
        var cursor: String?
        for _ in 0..<Self.mostPages {
            let page = try await call { [cursor] in
                try await client.listSnapshots(
                    path: .init(machineId: machineID), query: .init(limit: Self.pageLimit, cursor: cursor)
                ).ok.body.json
            }
            list.snapshots += page.items.map(MachineSnapshot.init)
            list.savesFirst = SavedFirst(page.savesFirst)
            list.savesFirstProblem = page.savesFirstProblem.map(MacProblem.init)
            list.turnsOff = page.turnsOff
            cursor = page.nextCursor
            if cursor == nil { break }
        }
        return list
    }

    public func picture(
        ofSnapshot id: String, of machineID: String
    ) async throws(MacFailure) -> MachinePicture {
        try await call {
            let picture = try await client.getSnapshotPicture(path: .init(machineId: machineID, snapshotId: id)).ok
            return MachinePicture(
                png: try await Data(collecting: picture.body.png, upTo: Self.longestPicture),
                tag: picture.headers.eTag)
        }
    }

    public func rename(
        snapshot id: String, of machineID: String, to name: String
    ) async throws(MacFailure) -> MachineSnapshot {
        MachineSnapshot(
            try await call {
                try await client.updateSnapshot(
                    path: .init(machineId: machineID, snapshotId: id),
                    body: .applicationMergePatchJson(.init(name: name))
                ).ok.body.json
            })
    }

    public func keep(
        _ isKept: Bool, snapshot id: String, of machineID: String
    ) async throws(MacFailure) -> MachineSnapshot {
        MachineSnapshot(
            try await call {
                if isKept {
                    return try await client.keepSnapshot(path: .init(machineId: machineID, snapshotId: id)).ok.body.json
                }
                return try await client.releaseSnapshot(path: .init(machineId: machineID, snapshotId: id)).ok.body.json
            })
    }

    // MARK: - Activity

    public func sessionUndo(of machineID: String) async throws(MacFailure) -> SessionUndo {
        SessionUndo(try await call { try await client.getSessionUndo(path: .init(machineId: machineID)).ok.body.json })
    }

    public func activity(
        of machineID: String, by actor: ActivityStep.Actor?, after cursor: String?
    ) async throws(MacFailure) -> ActivityPage {
        let page = try await call {
            try await client.listActivity(
                path: .init(machineId: machineID),
                query: .init(actor: actor.flatMap(Schemas.ActorKind.init), limit: Self.pageLimit, cursor: cursor)
            ).ok.body.json
        }
        return ActivityPage(page.items.map(ActivityStep.init), next: page.nextCursor)
    }

    // MARK: - Settings

    public func settings(of machineID: String) async throws(MacFailure) -> MachineSettings {
        let answer = try await call {
            let answer = try await client.getSettings(path: .init(machineId: machineID)).ok
            return (try answer.body.json, answer.headers.eTag)
        }
        return MachineSettings(answer.0, tag: answer.1)
    }

    public func change(
        _ change: SettingsChange, of machineID: String, tag: String
    ) async throws(MacFailure) -> MachineSettings {
        let answer = try await call {
            let answer = try await client.updateSettings(
                path: .init(machineId: machineID), headers: .init(ifMatch: tag),
                body: .applicationMergePatchJson(
                    .init(
                        name: change.name, startsAtLogin: change.startsAtLogin, cpuCount: change.cpuCount,
                        memoryBytes: change.memoryBytes, displayCount: change.displayCount, sound: change.sound))
            ).ok
            return (try answer.body.json, answer.headers.eTag)
        }
        return MachineSettings(answer.0, tag: answer.1)
    }

    public func change(
        _ change: NetworkChange, of machineID: String, tag: String, key: OrderKey
    ) async throws(MacFailure) -> MachineSettings {
        let answer = try await call {
            let answer = try await client.changeNetwork(
                path: .init(machineId: machineID), headers: .init(ifMatch: tag, idempotencyKey: key.field),
                body: .json(.init(network: change.network, internetAccess: change.internetAccess))
            ).ok
            return (try answer.body.json, answer.headers.eTag)
        }
        return MachineSettings(answer.0, tag: answer.1)
    }

    // MARK: - Orders

    public func carryOut(_ order: MacOrder, key: OrderKey) async throws(MacFailure) -> OrderAnswer {
        try await call {
            switch order {
            case .machine(let id, let order): return try await carryOut(order, on: id, key: key.field)
            case .create(let machine):
                let answer = try await client.createMachine(
                    headers: .init(idempotencyKey: key.field), body: .json(.init(machine)))
                return .creation(Creation(try answer.accepted.body.json))
            case .resumeCreation(let id):
                return .creation(
                    Creation(try await client.resumeCreation(path: .init(creationId: id)).accepted.body.json))
            case .deleteCreation(let id, _):
                _ = try await client.deleteCreation(
                    path: .init(creationId: id), headers: .init(idempotencyKey: key.field)
                ).noContent
                return .done
            case .cancelJob(let id):
                return .job(MacJob(try await client.cancelJob(path: .init(jobId: id)).ok.body.json))
            }
        }
    }

    private func carryOut(_ order: MachineOrder, on id: String, key: String) async throws -> OrderAnswer {
        let started: Components.Responses.JobStarted
        switch order {
        case .start:
            started = try await client.startMachine(path: .init(machineId: id), headers: .init(idempotencyKey: key))
                .accepted
        case .startFromDisk:
            started = try await client.startMachineFromDisk(
                path: .init(machineId: id), headers: .init(idempotencyKey: key)
            ).accepted
        case .suspend:
            started = try await client.suspendMachine(path: .init(machineId: id), headers: .init(idempotencyKey: key))
                .accepted
        case .restart:
            started = try await client.restartMachine(path: .init(machineId: id), headers: .init(idempotencyKey: key))
                .accepted
        case .shutDown:
            started = try await client.shutDownMachine(path: .init(machineId: id), headers: .init(idempotencyKey: key))
                .accepted
        case .forceStop:
            started = try await client.forceStopMachine(
                path: .init(machineId: id), headers: .init(idempotencyKey: key)
            ).accepted
        case .resume:
            _ = try await client.resumeMachine(path: .init(machineId: id)).ok
            return .done
        case .endSession:
            _ = try await client.endAgentSession(path: .init(machineId: id)).noContent
            return .done
        case .delete(let snapshotCount):
            started = try await client.deleteMachine(
                path: .init(machineId: id), query: .init(snapshotCount: snapshotCount),
                headers: .init(idempotencyKey: key)
            ).accepted
        case .clone(let clone):
            started = try await client.cloneMachine(
                path: .init(machineId: id), headers: .init(idempotencyKey: key),
                body: .json(
                    .init(
                        name: clone.name, snapshotId: clone.snapshotID, replacesTPM: clone.replacesTPM ? true : nil,
                        acceptsStall: clone.acceptsStall ? true : nil))
            ).accepted
        case .undoSession(let snapshotID):
            started = try await client.undoAgentSession(
                path: .init(machineId: id), headers: .init(idempotencyKey: key),
                body: .json(.init(snapshotId: snapshotID))
            ).accepted
        case .signIn(let isLocked):
            started = try await client.signIn(
                path: .init(machineId: id), headers: .init(idempotencyKey: key),
                body: .json(.init(isLocked: isLocked))
            ).accepted
        case .takeSnapshot(let name, let includesMemory, let acceptsStall):
            started = try await client.takeSnapshot(
                path: .init(machineId: id), headers: .init(idempotencyKey: key),
                body: .json(
                    .init(name: name, includesMemory: includesMemory, acceptsStall: acceptsStall ? true : nil))
            ).accepted
        case .revert(let snapshotID, let savesFirst):
            started = try await client.revertSnapshot(
                path: .init(machineId: id, snapshotId: snapshotID), headers: .init(idempotencyKey: key),
                body: .json(.init(savesFirst: .init(savesFirst)))
            ).accepted
        case .deleteSnapshot(let snapshotID, let acceptsStall):
            started = try await client.deleteSnapshot(
                path: .init(machineId: id, snapshotId: snapshotID),
                query: .init(acceptsStall: acceptsStall ? true : nil), headers: .init(idempotencyKey: key)
            ).accepted
        case .growDisk(let bytes):
            started = try await client.growDisk(
                path: .init(machineId: id), headers: .init(idempotencyKey: key), body: .json(.init(diskBytes: bytes))
            ).accepted
        }
        return .job(MacJob(try started.body.json))
    }
}
