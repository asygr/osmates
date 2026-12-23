import Foundation
import OSMatesApplication
import OSMatesDomain
import OSMatesRemoteAPI
import OSMatesRemoteProtocol

// The operations this Mac has. Another one answers `noSuchOperation`.
struct RemoteOperations: UnimplementedOperations {
    let service: any DeviceCallService

    func getHello(_ input: Operations.GetHello.Input) async throws -> Operations.GetHello.Output {
        .ok(.init(body: .json(.init(apiVersions: [1], isPaired: RemoteCaller.current?.device != nil))))
    }

    func getMac(_ input: Operations.GetMac.Input) async throws -> Operations.GetMac.Output {
        guard case .mac(let mac) = try await answer(.mac) else { throw Self.otherReply }
        return .ok(.init(body: .json(.init(mac))))
    }

    // MARK: - Pairing

    func startPairing(_ input: Operations.StartPairing.Input) async throws -> Operations.StartPairing.Output {
        guard case .json(let body) = input.body, let caller = RemoteCaller.current else { throw Self.unreadable }
        let request = try DevicePairingRequest(body)
        return .created(
            .init(
                body: .json(
                    try await pairing(
                        .startPairing(request, by: .init(key: caller.key, address: caller.address))))))
    }

    func revealPairingNonce(
        _ input: Operations.RevealPairingNonce.Input
    ) async throws -> Operations.RevealPairingNonce.Output {
        guard case .json(let body) = input.body, let caller = RemoteCaller.current else { throw Self.unreadable }
        var check = FieldCheck()
        let nonce = check.nonce(body.nonce, "/nonce")
        try check.finish()
        guard let nonce else { throw Self.unreadable }
        let id = try pairingID(input.path.pairingId)
        return .ok(.init(body: .json(try await pairing(.revealNonce(nonce, of: id, by: caller.key)))))
    }

    func getPairing(_ input: Operations.GetPairing.Input) async throws -> Operations.GetPairing.Output {
        let wait = input.query.wait ?? 0
        guard (0...30).contains(wait), let caller = RemoteCaller.current else { throw Self.unreadable }
        let id = try pairingID(input.path.pairingId)
        return .ok(.init(body: .json(try await pairing(.pairing(id, by: caller.key, wait: .seconds(wait))))))
    }

    func cancelPairing(_ input: Operations.CancelPairing.Input) async throws -> Operations.CancelPairing.Output {
        if let caller = RemoteCaller.current, let id = UUID(uuidString: input.path.pairingId) {
            _ = try await answer(.cancelPairing(id, by: caller.key))
        }
        return .noContent
    }

    private func pairing(_ call: DeviceCall) async throws -> Components.Schemas.Pairing {
        guard case .pairing(let pairing, let paired) = try await answer(call) else { throw Self.otherReply }
        if paired != nil { try await RemoteCaller.untilPaired() }
        return .init(pairing, paired)
    }

    private func pairingID(_ text: String) throws -> UUID {
        guard let id = UUID(uuidString: text) else { throw ProblemError(.noSuchPairing) }
        return id
    }

    // MARK: - The caller

    func getDevice(_ input: Operations.GetDevice.Input) async throws -> Operations.GetDevice.Output {
        .ok(.init(body: .json(try await device(.device(caller())))))
    }

    func updateDevice(_ input: Operations.UpdateDevice.Input) async throws -> Operations.UpdateDevice.Output {
        guard case .applicationMergePatchJson(let body) = input.body else { throw Self.unreadable }
        // A patch without a name changes nothing.
        guard let name = body.name else { return .ok(.init(body: .json(try await device(.device(caller()))))) }
        var check = FieldCheck()
        check.name(name, "/name")
        try check.finish()
        return .ok(.init(body: .json(try await device(change(.rename(name))))))
    }

    func removeDevice(_ input: Operations.RemoveDevice.Input) async throws -> Operations.RemoveDevice.Output {
        _ = try await answer(change(.remove))
        return .noContent
    }

    func addWatch(_ input: Operations.AddWatch.Input) async throws -> Operations.AddWatch.Output {
        guard case .json(let body) = input.body else { throw Self.unreadable }
        return .created(.init(body: .json(try await device(change(.addWatch(DeviceWatchRequest(body)))))))
    }

    func removeWatch(_ input: Operations.RemoveWatch.Input) async throws -> Operations.RemoveWatch.Output {
        if let watch = RemoteDeviceID(input.path.watchId) {
            _ = try await answer(change(.removeWatch(watch)))
        }
        return .noContent
    }

    private func device(_ call: DeviceCall) async throws -> Components.Schemas.Device {
        guard case .device(let listing) = try await answer(call) else { throw Self.otherReply }
        return .init(listing)
    }

    private func change(_ change: DeviceChange) throws -> DeviceCall {
        guard let run = RemoteCaller.run else { throw ProblemError(.notAdmitted) }
        return .change(change, run: run)
    }

    private func caller() throws -> RemoteDeviceID {
        guard let device = RemoteCaller.current?.device else { throw ProblemError(.notPaired) }
        return device.id
    }

    // MARK: -

    private static let unreadable = ProblemError(.unreadable)
    private static let otherReply = ProblemError(500, .internalError, "Something went wrong on this Mac.")

    private func answer(_ call: DeviceCall) async throws -> DeviceReply {
        let reply = try await service.answer(call)
        if case .refused(let reason) = reply { throw ProblemError(reason) }
        return reply
    }
}
