import Foundation
import HTTPTypes
import OSMatesApplication
import OSMatesMobileClient
import OSMatesMobileDevice
import OSMatesMobileDomain
import OpenAPIRuntime
import Synchronization

// osmates-remoted's end of a connection the app has to another Mac: it finds the Mac and carries each request.
public struct MacRelay: Sendable {
    // The app has one event stream, a picture or two and what the person does.
    static let mostRequests = 64

    let identity: TLSIdentity
    let agent: UserAgent

    public init(identity: TLSIdentity, agent: UserAgent) {
        self.identity = identity
        self.agent = agent
    }

    // The app reads lines of at most this.
    public static let longestCall = RelayLine.longestCall

    // Returns once either end went.
    public func serve(_ mac: OSMatesMobileDomain.PairedMac, over app: any LineChannel) async {
        defer { app.close() }
        let reached: ReachedMac
        do throws(MacFailure) {
            reached = try await ReachedMac.reach(mac, with: identity, agent: agent)
        } catch {
            await app.send(RelayLine.encode(RelayReply.failed(error)))
            return
        }
        defer { reached.close() }
        guard await app.send(RelayLine.encode(RelayReply.reached(reached.address))) else { return }
        await withTaskGroup(of: UInt64.self) { group in
            let running = Mutex<[UInt64: Task<Void, Never>]>([:])
            for await line in app.lines {
                switch RelayLine.decode(RelayCall.self, line) {
                case .cancel(let id): running.withLock { $0.removeValue(forKey: id) }?.cancel()
                case .send(let id, let request):
                    let count = running.withLock { $0.count }
                    guard count < Self.mostRequests, let asked = request.request else {
                        await app.send(RelayLine.encode(RelayReply.broken(id, .unreachable)))
                        continue
                    }
                    let task = Task { await carry(asked, request.body, id, to: reached, app) }
                    running.withLock { $0[id] = task }
                    group.addTask {
                        await task.value
                        running.withLock { $0[id] = nil }
                        return id
                    }
                // Only this app's own build is at the other end.
                case nil: app.close()
                }
            }
            for task in running.withLock({ $0.values.map(\.self) }) { task.cancel() }
        }
    }

    private func carry(
        _ request: HTTPRequest, _ body: Data?, _ id: UInt64, to mac: ReachedMac, _ app: any LineChannel
    ) async {
        do {
            guard let url = mac.url else { throw MacFailure.unreachable }
            let (response, answer) = try await mac.transport.send(
                request, body: body.map { HTTPBody($0) }, baseURL: url, operationID: "relay")
            await app.send(
                RelayLine.encode(
                    RelayReply.head(id, status: response.status.code, fields: [RelayField](response.headerFields))))
            if let answer {
                for try await bytes in answer {
                    var rest = Data(bytes)
                    while !rest.isEmpty {
                        try Task.checkCancellation()
                        let part = Data(rest.prefix(RelayLine.partSize))
                        guard await app.send(RelayLine.encode(RelayReply.part(id, part))) else { return }
                        rest = rest.dropFirst(part.count)
                    }
                }
            }
            await app.send(RelayLine.encode(RelayReply.end(id)))
        } catch {
            guard !Task.isCancelled else { return }
            await app.send(RelayLine.encode(RelayReply.broken(id, await mac.failure(error))))
        }
    }
}
