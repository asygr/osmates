import Foundation
import OSMatesScreenViewer
import OSMatesScreenWire
import Synchronization

// The Mac's end of one view. Without a look it sends no pictures.
public final class FakeScreen: Sendable {
    private struct State {
        var received: [ViewerMessage] = []
        var takesInput: Bool
        var noPicture: UInt8 = 0
        var inputs: UInt32 = 0
        var answersInput = true
        // Nothing arrives and nothing is sent, as on a network that stopped.
        var isStuck = false
        var held: [Data] = []
        var isClosed = false
        var marks: UInt32 = 0
    }

    // What the viewer reads. It ends with the view.
    public let outgoing: AsyncThrowingStream<Data, any Error>
    private let out: AsyncThrowingStream<Data, any Error>.Continuation
    private let displays: [ScreenDisplay]
    private let picture: FakePicture?
    private let state: Mutex<State>

    public init(displays: [ScreenDisplay], takesInput: Bool = true, look: ScreenLook? = nil) {
        self.displays = displays
        (outgoing, out) = AsyncThrowingStream.makeStream(of: Data.self)
        state = Mutex(State(takesInput: takesInput))
        picture = look.flatMap { look in displays.first.map { FakePicture(look, display: $0) } }
        send(.displays(displays))
        sendStatus()
        mark()
        guard let picture else { return }
        // It ends with the picture's messages, which end with this.
        Task { [weak self, messages = picture.messages] in
            for await message in messages { self?.send(message) }
        }
    }

    deinit { picture?.stop() }

    public var messages: [ViewerMessage] { state.withLock { $0.received } }
    public var inputs: [ScreenInput] {
        messages.compactMap { if case .input(_, let input) = $0 { input } else { nil } }
    }
    public var isClosed: Bool { state.withLock { $0.isClosed } }

    // MARK: - What a test or the Mac does

    public func send(_ message: HostMessage) {
        guard let data = try? message.encoded() else { return }
        state.withLock { state in
            if state.isStuck { state.held.append(data) } else { out.yield(data) }
        }
    }

    public func send(raw data: Data) { out.yield(data) }

    public func set(takesInput: Bool) {
        let isNew = state.withLock { state in
            defer { state.takesInput = takesInput }
            return state.takesInput != takesInput
        }
        if isNew { sendStatus() }
    }

    // 0 for a picture.
    public func set(noPicture: UInt8) {
        state.withLock { $0.noPicture = noPicture }
        sendStatus()
    }

    public func set(answersInput: Bool) { state.withLock { $0.answersInput = answersInput } }

    public func set(stuck isStuck: Bool) {
        state.withLock { state in
            state.isStuck = isStuck
            guard !isStuck else { return }
            for data in state.held { out.yield(data) }
            state.held = []
        }
    }

    public func mark() {
        let number = state.withLock { state in
            state.marks += 1
            return state.marks
        }
        send(.mark(number))
    }

    // Nil breaks the connection.
    public func end(_ code: ScreenClose?) {
        let isFirst = state.withLock { state in
            defer { state.isClosed = true }
            return !state.isClosed
        }
        guard isFirst else { return }
        picture?.stop()
        out.finish(throwing: ChannelEnd(code))
    }

    private func sendStatus() {
        let (noPicture, takesInput) = state.withLock { ($0.noPicture, $0.takesInput) }
        send(.status(picture: noPicture, takesInput: takesInput))
    }

    // MARK: - From the viewer

    public func take(_ data: Data) {
        guard let message = try? ViewerMessage.decode(data) else { return end(.malformed) }
        let (done, counts) = state.withLock { state -> (UInt32?, Bool) in
            guard !state.isStuck else { return (nil, false) }
            state.received.append(message)
            guard case .input = message else { return (nil, false) }
            state.inputs += 1
            return (state.answersInput ? state.inputs : nil, state.takesInput)
        }
        if let done { send(.inputDone(through: done)) }
        switch message {
        case .view(let view): picture?.show(view)
        case .frameDone(_, let sequence, _, _): picture?.frameDone(sequence)
        case .keyFrame: picture?.sendKeyFrame()
        case .input(_, let input): if counts { picture?.take(input) }
        case .setClipboard, .getClipboard, .markSeen: break
        }
    }

    // The viewer's end of this view, in this process.
    public var channel: any ScreenChannel { Channel(screen: self) }

    fileprivate func pong() async -> Bool {
        while !isClosed {
            if state.withLock({ !$0.isStuck }) { return true }
            guard (try? await Task.sleep(for: .milliseconds(20))) != nil else { return false }
        }
        return false
    }
}

private struct Channel: ScreenChannel {
    let screen: FakeScreen

    func receive() async throws(ChannelEnd) -> Data {
        do {
            // The stream keeps its place: each read takes the next one.
            var iterator = screen.outgoing.makeAsyncIterator()
            if let data = try await iterator.next() { return data }
        } catch {
            throw error as? ChannelEnd ?? ChannelEnd()
        }
        throw ChannelEnd()
    }

    func send(_ message: Data) { if !screen.isClosed { screen.take(message) } }
    func ping() async -> Bool { await screen.pong() }
    func close(_ code: ScreenClose) { screen.end(code) }
}
