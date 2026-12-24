import Foundation
import OSMatesDomain

// What osmates-remoted asks, each call answered with osmatesd's own word on the device it names.
extension DeviceAccess {
    public func answer(_ call: DeviceCall) async throws -> DeviceReply {
        do {
            return try await reply(to: call)
        } catch let refusal as DeviceRefusalReason {
            return .refused(refusal)
        } catch let problem as DevicePairingDesk.Problem {
            return .refused(DeviceRefusalReason(problem))
        } catch let refusal as QuestionLedger.Refusal {
            return .refused(DeviceRefusalReason(refusal))
        }
    }

    private func reply(to call: DeviceCall) async throws -> DeviceReply {
        switch call {
        case .serving(let report): try serving(report)
        case .connected(let id, let device, let address): await connected(id, device, from: address)
        case .disconnected(let id): await disconnected(id)
        case .uses(let device, let app, let system): uses(device, app: app, system: system)
        case .begin(let request): return .admission(try await begin(request))
        case .confirm(let assertion, let ticket, let passkey, let session):
            try await confirm(assertion, ticket: ticket, by: passkey, session: session)
        case .end(let id, let end): await self.end(id, end)
        case .refused(let request, let code): await refused(request, code: code)
        case .refusedStrangers(let count): await refusedStrangers(count)
        case .startPairing(let asked, let caller): return reply(try await start(asked, by: caller))
        case .revealNonce(let nonce, let id, let key): return reply(try await reveal(nonce, of: id, by: key))
        case .pairing(let id, let key, let wait): return reply(try await pairing(id, by: key, wait: wait))
        case .cancelPairing(let id, let key):
            if desk.cancel(id, by: key) { changed() }
        case .device(let id): return .device(try listing(id))
        case .change(let change, let run): return try self.change(change, run: run)
        case .screen(let machine, let run): return .viewer(try viewer(of: machine, run: run))
        case .mac: return .mac(try await description())
        case .questions(let device): return .questions(try await questions(for: device))
        case .question(let id, let device): return .question(try await question(id, for: device))
        case .answer(let token, let question, let way, let run):
            return .question(try await answerQuestion(question, with: token, by: way, run: run))
        case .browserAnswer(let decision, let digest, let question, let run):
            return .question(try await answerQuestion(question, with: decision, digest: digest, run: run))
        case .notifications(let device): return .notifications(notifications(of: try listing(device).device))
        // `DeviceCalls` answers these.
        case .machines, .order, .events, .files, .terminalClosed: throw DeviceRefusalReason.notAdmitted
        }
        return .done
    }

    // The keys are made once something serves with them.
    private func serving(_ report: DeviceListenerReport) throws {
        let keys: MacRemoteKeys
        do {
            keys = try macKeys()
        } catch {
            throw ServiceError.storageFailed("The keys this Mac signs with cannot be read: \(error)")
        }
        guard listener?.report != report else { return }
        listener = (report, keys)
        try? store.removeOldAttempts(at: now())
        changed()
    }

    private func served() throws -> (report: DeviceListenerReport, keys: MacRemoteKeys) {
        guard let listener else { throw DeviceRefusalReason.turnedOff }
        return listener
    }

    // MARK: - Pairing

    private func start(
        _ asked: DevicePairingRequest, by caller: DevicePairingDesk.Caller
    ) async throws -> DevicePairing {
        let mac = try served().report.key
        guard DeviceName.isSayable(asked.name), asked.model.map(DeviceName.isSayable) ?? true,
            asked.kind != .appleWatch
        else { throw DeviceRefusalReason.unreadable }
        let (pairing, isNew) = try desk.start(
            asked, by: caller, mac: mac, book: book(), at: now(), macNonce: Self.random())
        guard isNew else { return pairing }
        do {
            // The keys' thumbprints and never the secret, the commitment or a nonce.
            let ticket = try await audit.begin(
                AuditCall(
                    op: "startPairing",
                    detail: [
                        "method": AuditValue(asked.method.rawValue), "address": AuditValue(caller.address),
                        "keys": .array(asked.keys.thumbprints.map { AuditValue($0) }),
                    ], mustBeWritten: true),
                by: AuditActor(device: caller.reference(named: asked.name)), tool: nil)
            await audit.end(ticket, .ok, detail: [:])
        } catch {
            _ = desk.cancel(pairing.id, by: caller.key)
            throw DeviceRefusalReason.auditUnavailable
        }
        changed()
        if pairing.state == .person { ask() }
        return pairing
    }

    private func reveal(_ nonce: Data, of id: UUID, by key: DeviceTLSKey) async throws -> DevicePairing {
        let mac = try served().report.key
        defer { changed() }
        let pairing = try desk.reveal(nonce, of: id, by: key, mac: mac, at: now())
        if pairing.state == .person { ask() }
        return pairing
    }

    // Opening the app can take a while, which the device's answer doesn't wait for.
    private func ask() {
        Task { [presentQuestion] in await presentQuestion() }
    }

    private func pairing(_ id: UUID, by key: DeviceTLSKey, wait: Duration) async throws -> DevicePairing {
        let deadline = ContinuousClock.now + wait
        let first = try desk.own(id, by: key).pairing(at: now())
        guard first.state.isWaiting else { return first }
        while ContinuousClock.now < deadline {
            try await Task.sleep(for: timing.poll)
            let pairing = try desk.own(id, by: key).pairing(at: now())
            if pairing.state != first.state { return pairing }
        }
        return try desk.own(id, by: key).pairing(at: now())
    }

    private func reply(_ pairing: DevicePairing) -> DeviceReply {
        guard pairing.state == .allowed, let listener, let request = desk.request, request.id == pairing.id,
            let device = try? listing(request.caller.key.id)
        else { return .pairing(pairing, nil) }
        return .pairing(
            pairing,
            DevicePaired(
                macID: listener.keys.macID, macName: DeviceName.own(surroundings.name()),
                signingKey: JWK(listener.keys.signing.publicKey), sealingKey: JWK(listener.keys.sealing.publicKey),
                device: device))
    }

    // MARK: - Devices

    private func change(_ change: DeviceChange, run id: UUID) throws -> DeviceReply {
        guard running[id]?.isConfirmed == true || !change.needsConfirmation else {
            throw DeviceRefusalReason.notAdmitted
        }
        let device = try take(change.operation, of: nil, run: id).device.id
        _ = try listing(device)
        switch change {
        case .rename(let name):
            guard DeviceName.isSayable(name) else { throw DeviceRefusalReason.unreadable }
            try changeBook { $0.change(device) { $0.name = name } }
            changed()
            return .device(try listing(device))
        case .remove: try remove(device)
        case .addWatch(let request): return .device(try addWatch(request, to: device))
        case .removeWatch(let watch):
            if try book().device(watch)?.owner == device { try remove(watch) }
        case .notify(let wanted, let account):
            guard account.map({ $0.utf8.count <= 64 }) ?? true else { throw DeviceRefusalReason.unreadable }
            let wasOff = try listing(device).device.cloudAccount == nil
            try changeBook { $0.change(device) { $0.cloudAccount = wanted ? account ?? "" : nil } }
            // A device that had them off makes the zone anew before it asks. One that connects again only repeats itself.
            if wanted, wasOff, cloudFailure == .dataDeleted { cloudFailure = nil }
            changed()
            return .notifications(notifications(of: try listing(device).device))
        }
        return .done
    }

    private func listing(_ id: RemoteDeviceID) throws -> DeviceListing {
        guard let device = try book().device(id) else { throw DeviceRefusalReason.notPaired }
        return DeviceListing(device: device, watches: try book().watches(of: id))
    }

    private func addWatch(_ request: DeviceWatchRequest, to owner: RemoteDeviceID) throws -> DeviceListing {
        guard try listing(owner).device.kind == .iPhone else { throw DeviceRefusalReason.notAnIPhone }
        guard DeviceName.isSayable(request.name), request.model.map(DeviceName.isSayable) ?? true,
            request.keys.areKeys, request.keys.confirmation == nil
        else { throw DeviceRefusalReason.unreadable }
        let id = request.tlsKey.id
        // The same Watch once more, as after its app was installed anew.
        guard try book().device(id).map({ $0.owner == owner }) ?? true,
            try !book().isTaken(request.keys, by: id)
        else { throw DeviceRefusalReason.deviceKeyTaken }
        let watch = PairedDevice(
            id: id, name: request.name, kind: .appleWatch, model: request.model,
            fingerprint: request.tlsKey.fingerprint, keys: request.keys, pairedAt: now(), owner: owner)
        try changeBook { $0.add(watch) }
        changed()
        return DeviceListing(device: watch)
    }

    // MARK: - A machine's screen

    private func viewer(of machine: String, run id: UUID) throws -> DeviceReference {
        let device = try take("openView", of: machine, run: id).device
        guard isPaired(device.id) else { throw DeviceRefusalReason.notAdmitted }
        return device
    }

    // What an admitted request is there for, which it does once.
    func take(_ operation: String, of machine: String?, run id: UUID) throws -> Running {
        guard let run = running[id], run.operation == operation, run.machine == machine, !run.isSpent else {
            throw DeviceRefusalReason.notAdmitted
        }
        running[id]?.isSpent = true
        return run
    }

    // The device behind an order about machines, nil for a browser, and its line in the trail.
    func take(_ order: MachineOrder, run id: UUID) throws -> (device: PairedDevice?, ticket: AuditTicket?) {
        let run = try take(order.operation, of: order.machine, run: id)
        return (try known(run.device.id), run.ticket)
    }

    // MARK: - Keys in machines

    func keep(_ key: DeviceTerminalKey) throws {
        guard try !book().terminalKeys.contains(key) else { return }
        try changeBook { _ = $0.terminalKeys.insert(key) }
    }

    func forget(_ key: DeviceTerminalKey) throws {
        guard try book().terminalKeys.contains(key) else { return }
        try changeBook { _ = $0.terminalKeys.remove(key) }
    }

    // Those of devices that aren't paired any more.
    func leftoverKeys() -> [DeviceTerminalKey] {
        guard let book = try? book() else { return [] }
        return book.terminalKeys.filter { book.device($0.device) == nil }
    }

    // Throws for a caller this Mac doesn't know. Nil for a browser, which has none of a device's keys and settings.
    @discardableResult
    func known(_ id: RemoteDeviceID) throws -> PairedDevice? {
        guard !id.isPasskey else {
            guard passkey(id) != nil else { throw DeviceRefusalReason.notPaired }
            return nil
        }
        return try paired(id)
    }

    // A browser has no terminal and no files, so it is refused here.
    func paired(_ id: RemoteDeviceID) throws -> PairedDevice {
        _ = try served()
        guard let device = try book().device(id) else { throw DeviceRefusalReason.notPaired }
        return device
    }

    // `mac` is the one of a store both Macs use, by its device ID there; nil lets it send nothing again.
    public func allowArrivals(from device: RemoteDeviceID, as mac: String?) throws {
        guard try book().device(device)?.kind == .mac else { throw DeviceRefusalReason.notPaired }
        try changeBook { $0.change(device) { $0.sendsAs = mac } }
        changed()
    }

    // MARK: - The Mac

    private func description() async throws -> MacDescription {
        let macID = try macKeys().macID
        return MacDescription(
            id: macID, name: DeviceName.own(surroundings.name()), host: await surroundings.outline(),
            addresses: addresses())
    }
}
