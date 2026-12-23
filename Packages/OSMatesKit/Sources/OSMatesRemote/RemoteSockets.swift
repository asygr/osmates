import Crypto
import Foundation
import NIOCore
import OSMatesApplication
import OSMatesDomain

// The remote API's WebSockets: the tickets not used yet, each with the worker's socket behind it, and those that are
// open (docs/remote-protocol.md section 5).
final class RemoteSockets: Sendable {
    struct Ticket: Sendable {
        var path: String
        var expiresAt: Date
    }

    private struct Waiting {
        var device: RemoteDeviceID
        var machine: String
        var worker: any ViewChannel
        var expiry: Task<Void, Never>
    }

    private struct Open {
        weak var socket: ScreenSocket?
    }

    static let lifetime = Duration.seconds(30)
    private static let prefix = "/v1/sockets/"

    private let screens: any DeviceScreenOpener
    private let channel: @Sendable (FileHandle) -> any ViewChannel
    private let lifetime: Duration
    let timing: ScreenSocket.Timing
    private let state = Shared((paired: Set<RemoteDeviceID>(), waiting: [String: Waiting](), open: [Open]()))

    init(
        screens: any DeviceScreenOpener, lifetime: Duration = RemoteSockets.lifetime,
        timing: ScreenSocket.Timing = ScreenSocket.Timing(),
        channel: @escaping @Sendable (FileHandle) -> any ViewChannel
    ) {
        (self.screens, self.lifetime, self.timing, self.channel) = (screens, lifetime, timing, channel)
    }

    // `run` is the admitted request's. The view opens now, so every reason against it is told here, and it ends with a ticket nobody uses. A device that
    // asks again didn't get the one before.
    func ticket(for machine: String, as device: RemoteDeviceID, run: UUID) async throws -> Ticket {
        drop { $0.device == device && $0.machine == machine }
        let worker = channel(try await screens.openScreen(of: machine, run: run))
        let id = SymmetricKey(size: .bits256).withUnsafeBytes { $0.hexText }
        let expiresAt = Date.now + lifetime / .seconds(1)
        let expiry = Task { [weak self, lifetime] in
            try? await Task.sleep(for: lifetime)
            guard !Task.isCancelled else { return }
            self?.state.withLock { $0.waiting.removeValue(forKey: id) }?.worker.close()
        }
        let isPaired = state.withLock { state in
            guard state.paired.contains(device) else { return false }
            state.waiting[id] = Waiting(device: device, machine: machine, worker: worker, expiry: expiry)
            return true
        }
        guard isPaired else {
            expiry.cancel()
            worker.close()
            // The connection it came on is closed already.
            throw CancellationError()
        }
        return Ticket(path: Self.prefix + id, expiresAt: expiresAt)
    }

    // A device that was removed keeps no view behind a ticket, nor does one whose request was under way.
    func update(paired: Set<RemoteDeviceID>) {
        state.withLock { $0.paired = paired }
        drop { !paired.contains($0.device) }
    }

    private func drop(_ isGone: (Waiting) -> Bool) {
        let gone = state.withLock { state in
            let gone = state.waiting.filter { isGone($0.value) }
            for id in gone.keys { state.waiting[id] = nil }
            return gone.values
        }
        for ticket in gone {
            ticket.expiry.cancel()
            ticket.worker.close()
        }
    }

    // Once, and only for the device that got it.
    func take(_ path: String, by device: RemoteDeviceID) -> (any ViewChannel)? {
        guard path.hasPrefix(Self.prefix) else { return nil }
        let id = String(path.dropFirst(Self.prefix.count))
        let taken = state.withLock { state -> Waiting? in
            guard state.waiting[id]?.device == device else { return nil }
            return state.waiting.removeValue(forKey: id)
        }
        taken?.expiry.cancel()
        return taken?.worker
    }

    func holds(_ id: String, for device: RemoteDeviceID?) -> Bool {
        state.withLock { state in state.waiting[id].map { $0.device == device } ?? false }
    }

    func follow(_ socket: ScreenSocket) {
        state.withLock { state in
            state.open.removeAll { $0.socket == nil }
            state.open.append(Open(socket: socket))
        }
    }

    // This Mac stops serving: every viewer is told, and no ticket is good any more.
    func close() async {
        update(paired: [])
        let open = state.withLock { $0.open.compactMap(\.socket) }
        for socket in open { socket.end(.goingAway) }
        for socket in open { await socket.hasClosed() }
    }
}
