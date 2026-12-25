import Foundation
import OSMatesDomain

// Unpairing, the device key and the dials to other Macs.
extension RemoteSessions: RemoteDeviceService, RemoteDeviceHelperService {
    // What came of an ask of the device key, and the devices a new key dropped.
    struct KeyDone {
        let outcome: DeviceKeyOutcome
        let dropped: [DeviceReference]
    }

    struct PendingDial {
        let dial: RemoteDial
        let reply: CheckedContinuation<(outcome: RemoteDialOutcome, socket: FileHandle?), Never>
        let timeout: Task<Void, Never>
    }

    func deviceBook() throws -> RemoteDeviceBook {
        if let devices { return devices }
        do {
            let loaded = try store.loadDevices()
            devices = loaded
            return loaded
        } catch {
            throw ServiceError.storageFailed(.storage(.notRead(.passkeys, FailureReason(error))))
        }
    }

    func changeDevices(_ body: (inout RemoteDeviceBook) throws -> Void) throws {
        var changed = try deviceBook()
        try body(&changed)
        do {
            try store.saveDevices(changed)
        } catch {
            throw ServiceError.storageFailed(.storage(.notSaved(.passkeys, FailureReason(error))))
        }
        devices = changed
        passkeysChanged()
    }

    // MARK: - The person's

    public func remoteDevices() async throws -> RemoteDevices {
        let book = try deviceBook()
        return RemoteDevices(
            thisMac: book.thisMac, paired: try await api?.book().devices.map(RemoteDevices.Paired.init) ?? [],
            reached: try await knownMacs?.macs().map(RemoteDevices.Reached.init) ?? [],
            passkeys: book.passkeys.map(\.listing))
    }

    private enum Unpaired {
        case device(PairedDevice)
        case mac(KnownMac)
        case passkey(Passkey)

        var reference: DeviceReference {
            switch self {
            case .device(let device): device.reference
            case .mac(let mac): mac.reference
            case .passkey(let passkey): passkey.reference
            }
        }
    }

    // By id or name. Two Macs that use each other are both a device and a known Mac under one name, and both go.
    public func unpairDevice(_ name: String) async throws -> DeviceReference {
        let devices = try await api?.book().devices ?? []
        let macs = try await knownMacs?.macs() ?? []
        let all =
            devices.map(Unpaired.device) + macs.map(Unpaired.mac)
            + (try deviceBook().passkeys.map(Unpaired.passkey))
        let named =
            all.first { $0.reference.id.rawValue == name }.map { [$0] } ?? all.filter { $0.reference.name == name }
        guard let first = named.first else { throw Self.refused(.noSuchMac(name)) }
        guard Set(named.map(\.reference.fingerprint)).count == 1 else { throw Self.refused(.ambiguous(name)) }
        for gone in named { try await unpair(gone) }
        return first.reference
    }

    private func unpair(_ gone: Unpaired) async throws {
        switch gone {
        case .device(let device): _ = try await api?.removePairedDevice(device.id)
        case .mac(let mac): _ = try await knownMacs?.forgetKnownMac(mac.id.rawValue)
        // Its subscriptions go with it, and the helper ends its pages' sessions once its state leaves it out.
        case .passkey(let passkey):
            try changeDevices { $0.passkeys.removeAll { $0.id == passkey.id } }
            changed()
        }
    }

    private static func refused(_ problem: RemoteDeviceProblem) -> ServiceError {
        .invalidInput(FailureReason(problem))
    }

    // MARK: - The device key

    // Reads the key once with the keychain's dialog; answers after it, or once `keyRequest` passes.
    public func allowDeviceKey() async throws -> RemoteStatus {
        _ = await askKey(.allow)
        return try await remoteStatus()
    }

    public func renewDeviceKey() async throws -> DeviceKeyRenewal {
        switch await askKey(.renew) {
        case let done? where done.outcome.isReady:
            return DeviceKeyRenewal(status: try await remoteStatus(), dropped: done.dropped)
        case let done?:
            let problem = if case .refused(let problem) = done.outcome { problem.reason } else { "" }
            throw ServiceError.remoteUnavailable(.remote(.keyRefused(problem)))
        case nil:
            throw ServiceError.remoteUnavailable(.remote(.keyTooLate))
        }
    }

    // An ask the helper hasn't answered yet takes the same one, so the person sees one dialog.
    private func askKey(_ action: DeviceKeyRequest.Action) async -> KeyDone? {
        let request: DeviceKeyRequest
        if let pending = keyRequest, pending.action == action {
            request = pending
        } else {
            keyRequests += 1
            request = DeviceKeyRequest(number: keyRequests, action: action)
            keyRequest = request
            changed()
        }
        if !helperRunning {
            Task { await launcher.wake() }
        }
        let timeout = Task { [weak self, limit = timing.keyRequest] in
            try? await Task.sleep(for: limit)
            guard !Task.isCancelled else { return }
            await self?.keyWaitEnded(request.number)
        }
        defer { timeout.cancel() }
        return await withCheckedContinuation { keyWaiters[request.number, default: []].append($0) }
    }

    private func keyWaitEnded(_ number: UInt64) {
        for waiter in keyWaiters.removeValue(forKey: number) ?? [] {
            waiter.resume(returning: nil)
        }
    }

    // A new key drops every pairing, on both sides, since each paired device pins the old one.
    public func deviceKeyDone(_ request: DeviceKeyRequest, _ outcome: DeviceKeyOutcome) async throws {
        if keyRequest?.number == request.number {
            keyRequest = nil
        }
        let serves = (try? currentSettings())?.network == true
        var dropped: [DeviceReference] = []
        switch outcome {
        case .ready(let fingerprint):
            outgoingKey = nil
            if request.action == .renew {
                // A browser's passkey belongs to the page's name, whatever this Mac's key is.
                try changeDevices { $0 = RemoteDeviceBook(thisMac: fingerprint, passkeys: $0.passkeys) }
                dropped += try await api?.removeAll() ?? []
                dropped += try await knownMacs?.removeAll() ?? []
            } else if try deviceBook().thisMac == nil {
                try changeDevices { $0.thisMac = fingerprint }
            }
            if serves, !network.isListening {
                network = .starting
            }
        case .refused(let problem):
            outgoingKey = problem
            if serves {
                network = .keyRefused(problem)
            }
        }
        changed()
        for waiter in keyWaiters.removeValue(forKey: request.number) ?? [] {
            waiter.resume(returning: KeyDone(outcome: outcome, dropped: dropped))
        }
    }

    // MARK: - The helper's

    public func reportNetwork(_ state: RemoteNetworkState) async throws {
        network = state
        if state.isListening {
            outgoingKey = nil
        } else {
            await api?.stopped()
        }
    }

    // MARK: - Dials

    // What osmates-remoted made of the dial, which wakes it when it doesn't run.
    public func dial(
        _ dial: RemoteDial, within limit: Duration
    ) async -> (outcome: RemoteDialOutcome, socket: FileHandle?) {
        let id = dial.id
        let wakes = !helperRunning
        return await withCheckedContinuation { continuation in
            let timeout = Task { [weak self] in
                try? await Task.sleep(for: limit)
                guard !Task.isCancelled else { return }
                await self?.dialTimedOut(id)
            }
            dials[id] = PendingDial(dial: dial, reply: continuation, timeout: timeout)
            changed()
            if wakes {
                Task { await launcher.wake() }
            }
        }
    }

    public func dialed(_ dial: RemoteDialID, _ outcome: RemoteDialOutcome, socket: FileHandle?) async throws {
        switch outcome {
        case .connected, .answered: outgoingKey = nil
        case .keyRefused(let problem): outgoingKey = problem
        case .failed: break
        }
        guard let pending = dials.removeValue(forKey: dial) else {
            throw ServiceError.remoteUnavailable("osmatesd no longer waits for this connection")
        }
        pending.timeout.cancel()
        changed()
        pending.reply.resume(returning: (outcome, socket))
    }

    private func dialTimedOut(_ id: RemoteDialID) {
        guard let pending = dials.removeValue(forKey: id) else { return }
        changed()
        pending.reply.resume(returning: (.failed("osmates-remoted didn't reach the other Mac in time"), nil))
    }
}
