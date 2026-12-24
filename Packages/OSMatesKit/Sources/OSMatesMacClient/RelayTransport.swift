import Foundation
import HTTPTypes
import OSMatesApplication
import OSMatesMobileDomain
import OpenAPIRuntime
import Synchronization

// The app's end: the generated client's requests as lines to osmates-remoted.
final class RelayTransport: ClientTransport {
    private struct Exchange {
        var head: CheckedContinuation<(HTTPResponse, HTTPBody?), any Error>?
        var body: AsyncThrowingStream<ArraySlice<UInt8>, any Error>.Continuation
        var bytes: AsyncThrowingStream<ArraySlice<UInt8>, any Error>
    }

    private struct State {
        var next: UInt64 = 1
        var exchanges: [UInt64: Exchange] = [:]
        var ended: MacFailure?
    }

    private let lines: any LineChannel
    private let state = Mutex(State())

    init(_ lines: any LineChannel) {
        self.lines = lines
    }

    // Where the Mac answered. Then the replies go to their requests until the socket ends.
    static func open(_ lines: any LineChannel) async throws(MacFailure) -> (RelayTransport, MacAddress) {
        var replies = lines.lines.makeAsyncIterator()
        let first = await withTaskCancellationHandler {
            await replies.next()
        } onCancel: {
            lines.close()
        }
        switch first.flatMap({ RelayLine.decode(RelayReply.self, $0) }) {
        case .reached(let address):
            let transport = RelayTransport(lines)
            Task { await transport.read() }
            return (transport, address)
        case .failed(let failure):
            lines.close()
            throw failure
        default:
            lines.close()
            throw .unreachable
        }
    }

    private func read() async {
        for await line in lines.lines {
            guard let reply = RelayLine.decode(RelayReply.self, line) else { break }
            take(reply)
        }
        end(.unreachable)
    }

    private func take(_ reply: RelayReply) {
        switch reply {
        case .head(let id, let status, let fields):
            let (head, bytes) = state.withLock { state in
                let exchange = state.exchanges[id]
                state.exchanges[id]?.head = nil
                return (exchange?.head, exchange?.bytes)
            }
            guard let head, let bytes else { return }
            head.resume(
                returning: (
                    HTTPResponse(status: .init(code: status), headerFields: HTTPFields(fields)),
                    HTTPBody(bytes, length: .unknown)
                ))
        case .part(let id, let data):
            _ = state.withLock { $0.exchanges[id]?.body }?.yield(ArraySlice(data))
        case .end(let id): finish(id, nil)
        case .broken(let id, let failure): finish(id, failure)
        case .reached, .failed: break
        }
    }

    private func finish(_ id: UInt64, _ failure: MacFailure?) {
        guard let exchange = state.withLock({ $0.exchanges.removeValue(forKey: id) }) else { return }
        let error = failure.map(Self.error) ?? MacFailure.unreachable
        exchange.head?.resume(throwing: error)
        exchange.body.finish(throwing: failure == nil ? nil : error)
    }

    // As URLSession says it, so that what may arrive twice is sent once more.
    private static func error(_ failure: MacFailure) -> any Error {
        failure == .endedAfterKey ? URLError(.networkConnectionLost) : failure
    }

    private func end(_ failure: MacFailure) {
        let left = state.withLock { state in
            state.ended = failure
            return state.exchanges.keys.map(\.self)
        }
        for id in left { finish(id, failure) }
    }

    func close() { lines.close() }

    func send(
        _ request: HTTPRequest, body: HTTPBody?, baseURL: URL, operationID: String
    ) async throws -> (HTTPResponse, HTTPBody?) {
        var sent: Data?
        if let body { sent = try await Data(collecting: body, upTo: RelayLine.longestCall / 2) }
        let id = state.withLock { state in
            defer { state.next += 1 }
            return state.next
        }
        let call = RelayLine.encode(RelayCall.send(id, RelayRequest(request, body: sent)))
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { head in
                let (bytes, body) = AsyncThrowingStream.makeStream(of: ArraySlice<UInt8>.self)
                body.onTermination = { [weak self] reason in
                    if case .cancelled = reason { self?.cancel(id) }
                }
                let ended = state.withLock { state in
                    if state.ended == nil {
                        state.exchanges[id] = Exchange(head: head, body: body, bytes: bytes)
                    }
                    return state.ended
                }
                if let ended { return head.resume(throwing: ended) }
                Task {
                    if Task.isCancelled { return cancel(id) }
                    if await !lines.send(call) { finish(id, .unreachable) }
                }
            }
        } onCancel: {
            cancel(id)
        }
    }

    private func cancel(_ id: UInt64) {
        let exchange = state.withLock { $0.exchanges.removeValue(forKey: id) }
        guard let exchange else { return }
        exchange.head?.resume(throwing: CancellationError())
        exchange.body.finish(throwing: CancellationError())
        Task { await lines.send(RelayLine.encode(RelayCall.cancel(id))) }
    }
}
