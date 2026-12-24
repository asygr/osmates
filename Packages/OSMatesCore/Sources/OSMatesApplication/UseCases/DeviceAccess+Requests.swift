import CryptoKit
import Foundation
import OSMatesDomain

// A device's and a browser's requests: one answer for each Idempotency-Key, the confirmation, and the trail.
extension DeviceAccess {
    // Throws when the devices can't be read, which doesn't say that this one was removed.
    func begin(_ request: DeviceRequest) async throws -> DeviceAdmission {
        let device = try book().device(request.device)
        let passkey = passkey(request.device)
        guard let caller = device?.reference ?? passkey?.reference else { return .refused(.notPaired) }
        // The page is served without the devices' listener.
        guard let keys = passkey == nil ? listener?.keys : try macKeys() else { return .refused(.turnedOff) }
        let fingerprint = request.fingerprint(keys.requests)
        // Before the confirmation: the person isn't asked again for an answer that got lost.
        if let key = request.key {
            do {
                if let kept = try await kept(key, request, fingerprint, of: caller) { return kept }
            } catch let refusal as DeviceRefusalReason {
                await refused(request, code: refusal.name)
                return .refused(refusal)
            } catch {
                return .refused(.notKept)
            }
        }
        if request.needsConfirmation, let passkey {
            if let asked = await confirmation(request, fingerprint, from: passkey) { return asked }
        } else if request.needsConfirmation {
            guard let device, let key = device.keys.confirmation else {
                await refused(request, code: DeviceRefusalReason.confirmationImpossible.name)
                return .refused(.confirmationImpossible)
            }
            guard confirms(request, fingerprint, with: key, on: keys.macID) else {
                let nonce = Base64URL.encode(Self.random())
                nonces.add(nonce, for: device.id, about: fingerprint, at: now())
                // Each first request goes without one, which is no refusal.
                if request.signature != nil { await refused(request, code: "confirmationRequired") }
                return .confirm(nonce: nonce, keyID: key.thumbprint, macID: keys.macID)
            }
        }
        return await run(request, fingerprint, of: caller)
    }

    private func confirms(_ request: DeviceRequest, _ fingerprint: Data, with key: JWK, on macID: String) -> Bool {
        guard let signature = request.signature else { return false }
        // Spent before anything else is looked at.
        let isOwn = nonces.take(signature.nonce, by: request.device, about: fingerprint, at: now())
        return isOwn && signature.macID == macID && signature.keyID == key.thumbprint && signature.isValid(for: key)
    }

    private func kept(
        _ key: String, _ request: DeviceRequest, _ fingerprint: Data, of device: DeviceReference
    ) async throws -> DeviceAdmission? {
        if let other = underWay(key, of: device.id) {
            throw other.fingerprint == fingerprint ? DeviceRefusalReason.keyInUse : .keyReused
        }
        guard let attempt = try store.attempt(of: device.id, key: key), !attempt.isOver(at: now()) else { return nil }
        guard attempt.fingerprint == fingerprint else { throw DeviceRefusalReason.keyReused }
        guard case .answered(let answer) = attempt.state else { throw DeviceRefusalReason.outcomeUnknown }
        var detail = Self.detail(of: request)
        if let line = attempt.line { detail["repeats"] = AuditValue(line) }
        let ticket = try? await audit.begin(
            AuditCall(op: request.operation, machine: Self.machine(of: request), detail: detail),
            by: AuditActor(device: device), tool: nil)
        await audit.end(ticket, .ok, detail: ["status": AuditValue(answer.status)])
        return .again(answer)
    }

    private func underWay(_ key: String, of device: RemoteDeviceID) -> DeviceAttempt? {
        running.values.lazy.compactMap(\.attempt).first { $0.device == device && $0.key == key }
    }

    private func run(
        _ request: DeviceRequest, _ fingerprint: Data, of device: DeviceReference
    ) async -> DeviceAdmission {
        let id = UUID()
        let at = now()
        // Has its place before the first wait, so that the same request twice runs once.
        var attempt = request.key.map {
            DeviceAttempt(device: device.id, key: $0, fingerprint: fingerprint, startedAt: at)
        }
        // Only a confirmed request that needs it gets here.
        running[id] = Running(
            device: device, address: request.address, operation: request.operation, machine: request.machine,
            isConfirmed: request.needsConfirmation, fingerprint: fingerprint, attempt: attempt)
        var ticket: AuditTicket?
        if request.isAudited {
            var detail = Self.detail(of: request)
            if request.needsConfirmation { detail["confirmed"] = AuditValue(true) }
            do {
                ticket = try await audit.begin(
                    AuditCall(
                        op: request.operation, machine: Self.machine(of: request), detail: detail, mustBeWritten: true),
                    by: AuditActor(device: device), tool: nil)
            } catch {
                running[id] = nil
                return .refused(.auditUnavailable)
            }
            seen(device.id)
        }
        // Removed, or the helper went, while the line was written.
        guard running[id] != nil, isPaired(device.id) else {
            running[id] = nil
            let refusal = isPaired(device.id) ? DeviceRefusalReason.turnedOff : .notPaired
            await end(ticket, refusal: refusal)
            return .refused(refusal)
        }
        attempt?.line = ticket?.seq
        running[id]?.ticket = ticket
        running[id]?.attempt = attempt
        if let attempt {
            do {
                try store.save(attempt)
            } catch {
                running[id] = nil
                await end(ticket, refusal: .notKept)
                return .refused(.notKept)
            }
        }
        return .run(id)
    }

    private func end(_ ticket: AuditTicket?, refusal: DeviceRefusalReason) async {
        guard let ticket else { return }
        await audit.end(ticket, AuditOutcome(.refused, error: refusal.name), detail: [:])
    }

    func end(_ id: UUID, _ end: DeviceRequestEnd) async {
        guard let run = running.removeValue(forKey: id) else { return }
        if var attempt = run.attempt, isPaired(attempt.device) {
            switch end {
            case .answered(_, let answer?):
                attempt.state = .answered(answer)
                // Until it is written, the one on disk says that the outcome isn't known, which is then still true.
                try? store.save(attempt)
            case .answered(_, nil):
                attempt.state = .unknown
                try? store.save(attempt)
            case .refused: try? store.removeAttempt(of: attempt.device, key: attempt.key)
            }
        }
        guard let ticket = run.ticket else { return }
        switch end {
        case .answered(let status, _):
            await audit.end(ticket, .ok, detail: run.detail.merging(["status": AuditValue(status)]) { $1 })
        case .refused(let code):
            await audit.end(ticket, AuditOutcome(.refused, error: code), detail: run.detail)
        }
    }

    // A file's name or a text's size, which its request's line says at its end.
    func note(_ detail: [String: AuditValue], run id: UUID) {
        running[id]?.detail.merge(detail) { $1 }
    }

    // What a paired device asked for and didn't get, before anything of it ran.
    func refused(_ request: DeviceRequest, code: String) async {
        guard let device = try? reference(request.device) else { return }
        let ticket = try? await audit.begin(
            AuditCall(op: request.operation, machine: Self.machine(of: request), detail: Self.detail(of: request)),
            by: AuditActor(device: device), tool: nil)
        await audit.end(ticket, AuditOutcome(.refused, error: code), detail: [:])
    }

    // Anyone on the network can send these, so they get one line in a while.
    func refusedStrangers(_ count: Int) async {
        guard count > 0 else { return }
        let ticket = try? await audit.begin(
            AuditCall(op: "unknownDevices", detail: ["count": AuditValue(count)]), by: .osmatesd, tool: nil)
        await audit.end(ticket, AuditOutcome(.refused, error: DeviceRefusalReason.notPaired.name), detail: [:])
    }

    private static func detail(of request: DeviceRequest) -> [String: AuditValue] {
        connectionDetail(of: request.device).merging(["address": AuditValue(request.address)]) { $1 }
    }

    private static func machine(of request: DeviceRequest) -> AuditMachine? {
        request.machine.map { name in
            VirtualMachineID(name).map { AuditMachine(id: $0) } ?? AuditMachine(name: name)
        }
    }

    // MARK: - Connections

    func connected(_ id: UUID, _ device: RemoteDeviceID, from address: String) async {
        guard connections[id] == nil, let reference = try? reference(device) else { return }
        let actor = AuditActor(device: reference)
        connections[id] = actor
        seen(device)
        await audit.session(
            actor, opened: true,
            detail: Self.connectionDetail(of: device).merging(["address": AuditValue(address)]) { $1 })
    }

    func disconnected(_ id: UUID) async {
        confirmations.end(id)
        guard let actor = connections.removeValue(forKey: id) else { return }
        if let device = actor.session.flatMap(RemoteDeviceID.init) { seen(device) }
        await audit.session(actor, opened: false, detail: Self.connectionDetail(of: actor))
    }

    // For the list on the Mac, to the minute: each request would otherwise write the file.
    private func seen(_ device: RemoteDeviceID) {
        let at = now().wholeSeconds
        guard let last = try? book().device(device), last.lastUsedAt.map({ at.timeIntervalSince($0) >= 60 }) ?? true
        else { return }
        try? changeBook { $0.change(device) { $0.lastUsedAt = at } }
        changed()
    }

    func uses(_ device: RemoteDeviceID, app: String?, system: String?) {
        guard let known = try? book().device(device), known.appVersion != app || known.systemVersion != system
        else { return }
        try? changeBook {
            $0.change(device) {
                $0.appVersion = app
                $0.systemVersion = system
            }
        }
        changed()
    }
}
