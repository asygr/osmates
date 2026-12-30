import Foundation
import Network
import OSMatesApplication
import Synchronization

// A connection of the guest's the filter diverted, as the relays use it: Network.framework's from a listener on the
// Mac's address, or a stream another program's TCP/IP stack hands over (ADR-0300).
protocol GuestConnection: AnyObject, Sendable {
    // Calls back on `queue`, once, after the connection failed or ended.
    func begin(on queue: DispatchQueue, ended: @escaping @Sendable () -> Void)
    func receive(upTo count: Int, _ received: @escaping @Sendable (Data?, _ isComplete: Bool, (any Error)?) -> Void)
    func send(_ data: Data, sent: @escaping @Sendable ((any Error)?) -> Void)
    // Nothing more is sent.
    func finish()
    func end(reset: Bool)
}

extension NWConnection: GuestConnection {
    func begin(on queue: DispatchQueue, ended: @escaping @Sendable () -> Void) {
        stateUpdateHandler = { state in
            switch state {
            case .failed, .cancelled: ended()
            default: break
            }
        }
        start(queue: queue)
    }

    func receive(upTo count: Int, _ received: @escaping @Sendable (Data?, Bool, (any Error)?) -> Void) {
        receive(minimumIncompleteLength: 1, maximumLength: count) { data, _, isComplete, error in
            received(data, isComplete, error)
        }
    }

    func send(_ data: Data, sent: @escaping @Sendable ((any Error)?) -> Void) {
        send(content: data, completion: .contentProcessed { sent($0) })
    }

    func finish() {
        send(content: nil, contentContext: .finalMessage, isComplete: true, completion: .idempotent)
    }

    func end(reset: Bool) {
        reset ? forceCancel() : cancel()
    }
}

// What is sent goes in order, on one task; a reset also goes to the guest as a frame, as the stream carries none.
final class HandedConnection: GuestConnection {
    private enum Step: Sendable {
        case send(Data, @Sendable ((any Error)?) -> Void)
        case finish
        case close
    }

    private struct State {
        var queue: DispatchQueue?
        var ended: (@Sendable () -> Void)?
    }

    private let stream: any HostStream
    private let resetGuest: @Sendable () -> Void
    private let steps: AsyncStream<Step>
    private let next: AsyncStream<Step>.Continuation
    private let state = Mutex(State())

    init(_ stream: any HostStream, resetGuest: @escaping @Sendable () -> Void) {
        self.stream = stream
        self.resetGuest = resetGuest
        (steps, next) = AsyncStream.makeStream()
    }

    func begin(on queue: DispatchQueue, ended: @escaping @Sendable () -> Void) {
        state.withLock { $0 = State(queue: queue, ended: ended) }
        Task { [weak self, stream, steps] in
            for await step in steps {
                switch step {
                case .send(let data, let sent):
                    var failure: (any Error)?
                    do { try await stream.write(data) } catch { failure = error }
                    queue.async { [failure] in sent(failure) }
                    if failure != nil { self?.tellEnded() }
                case .finish:
                    await stream.finishWriting()
                case .close:
                    stream.close(reset: false)
                    self?.tellEnded()
                }
            }
        }
    }

    func receive(upTo count: Int, _ received: @escaping @Sendable (Data?, Bool, (any Error)?) -> Void) {
        guard let queue = state.withLock({ $0.queue }) else { return }
        Task { [stream] in
            do {
                let data = try await stream.read(upTo: count)
                queue.async { received(data, data == nil, nil) }
            } catch {
                queue.async { received(nil, false, error) }
            }
        }
    }

    func send(_ data: Data, sent: @escaping @Sendable ((any Error)?) -> Void) {
        next.yield(.send(data, sent))
    }

    func finish() {
        next.yield(.finish)
    }

    func end(reset: Bool) {
        if reset {
            resetGuest()
            stream.close(reset: true)
            tellEnded()
        } else {
            next.yield(.close)
        }
        next.finish()
    }

    private func tellEnded() {
        let (queue, ended) = state.withLock { state in
            defer { state.ended = nil }
            return (state.queue, state.ended)
        }
        if let queue, let ended { queue.async(execute: ended) }
    }
}
