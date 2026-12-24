import Foundation
import OSMatesScreenWire
import Synchronization

// The viewer's end of docs/remote-protocol.md section 5.1.
final class ScreenConnection: Sendable {
    struct Timing: Sendable {
        // The rule is at least every 10 s. A person waits less long for a picture that stopped.
        var ping = Duration.seconds(2)
        // From a ping or an input without an answer. The first answer on a mobile network can take a second.
        var stall = Duration.seconds(3)
        var silence = ScreenWire.longestSilence
    }

    enum Event: Sendable {
        // With when it arrived, on `ScreenClock.seconds`.
        case message(HostMessage, at: Double)
        // The Mac hasn't answered for a while. The inputs that waited here are lost.
        case stalled(lostInputs: Int)
        case resumed
        case ended(ScreenClose?, lostInputs: Int)
    }

    private struct State {
        var inputs = InputWindow()
        // After the first mark: before it the Mac can't tell how old an input is.
        var isMarked = false
        var takesInput = false
        var isStopped = false
        var isViewed = false
        var isStalled = false
        var lastHeard = ScreenClock.milliseconds
        var pinged: Int64?
        var didEnd = false
        var canSend: Bool { isMarked && takesInput && !isStopped && isViewed && !isStalled && !didEnd }
    }

    let events: AsyncStream<Event>
    private let event: AsyncStream<Event>.Continuation
    private let channel: any ScreenChannel
    private let timing: Timing
    private let opened = ScreenClock.milliseconds
    private let state = Mutex(State())

    init(_ channel: any ScreenChannel, timing: Timing = Timing()) {
        self.channel = channel
        self.timing = timing
        (events, event) = AsyncStream.makeStream(of: Event.self)
    }

    // Reads until the channel ends or the task is cancelled.
    func run() async {
        await withTaskCancellationHandler {
            await withTaskGroup(of: Void.self) { group in
                group.addTask { await self.read() }
                group.addTask { await self.watch() }
                await group.next()
                group.cancelAll()
            }
        } onCancel: {
            close()
        }
    }

    func send(_ message: ViewerMessage) {
        guard let data = try? message.encoded() else { return }
        state.withLock { state in
            guard !state.didEnd else { return }
            if case .view(let view) = message { state.isViewed = !view.displays.isEmpty }
            channel.send(data)
        }
    }

    // False when it can't go now. `madeAt` is the event's own time, on `ScreenClock.seconds`.
    @discardableResult
    func send(_ input: ScreenInput, madeAt: Double) -> Bool {
        let time = milliseconds - Int64(max(0, ScreenClock.seconds - madeAt) * 1000)
        return state.withLock { state in
            guard state.canSend else { return false }
            for message in state.inputs.add(input, time: UInt32(truncatingIfNeeded: max(0, time))) {
                channel.send(message)
            }
            return true
        }
    }

    // Nothing the person did so far goes to the machine anymore.
    func stopInput() {
        state.withLock { state in
            state.isStopped = true
            state.inputs.drop()
        }
    }

    func resumeInput() {
        state.withLock { state in
            state.isStopped = false
            letGo(&state)
        }
    }

    func close(_ code: ScreenClose = .done) {
        guard end(code, tells: false) else { return }
        channel.close(code)
    }

    // MARK: -

    private var milliseconds: Int64 { ScreenClock.milliseconds - opened }

    private func letGo(_ state: inout State) {
        guard state.canSend else { return }
        for message in state.inputs.letGo(time: UInt32(truncatingIfNeeded: milliseconds)) { channel.send(message) }
    }

    private func read() async {
        do throws(ChannelEnd) {
            while !Task.isCancelled {
                let data = try await channel.receive()
                let now = ScreenClock.seconds
                heard()
                guard let message = try? take(data) else { return fail(.malformed) }
                switch message {
                case .known(let message): event.yield(.message(message, at: now))
                case .unknown: continue
                }
            }
        } catch {
            end(error.code, tells: true)
        }
    }

    private enum Read {
        case known(HostMessage)
        // Of a later version.
        case unknown
    }

    private func take(_ data: Data) throws(ScreenWire.Problem) -> Read {
        guard let message = try HostMessage.decode(data) else { return .unknown }
        let isRight = state.withLock { state in
            switch message {
            case .mark(let number):
                // Here and not where the app reads: a slow app would make its own input look old.
                state.isMarked = true
                let answer = ViewerMessage.markSeen(number, milliseconds: UInt32(truncatingIfNeeded: milliseconds))
                if let answer = try? answer.encoded() { channel.send(answer) }
            case .inputDone(let through):
                guard let room = state.inputs.done(through: through) else { return false }
                for message in room { channel.send(message) }
            case .status(_, let takesInput):
                state.takesInput = takesInput
                if !takesInput {
                    state.isStopped = false
                    state.inputs.drop()
                    state.inputs.forgetHeld()
                }
            default: break
            }
            return true
        }
        guard isRight else { throw .malformed }
        return .known(message)
    }

    private func heard() {
        let didResume = state.withLock { state in
            state.lastHeard = ScreenClock.milliseconds
            guard state.isStalled else { return false }
            state.isStalled = false
            letGo(&state)
            return true
        }
        if didResume { event.yield(.resumed) }
    }

    // How long the Mac has owed an answer without a sign of life.
    private func wait(_ state: State, now: Int64) -> Duration {
        let input = state.inputs.oldest.map { Int64(UInt32(truncatingIfNeeded: now - opened) &- $0) }
        let owed = max(input ?? 0, state.pinged.map { now - $0 } ?? 0)
        return .milliseconds(min(owed, now - state.lastHeard))
    }

    private func watch() async {
        let step = min(timing.ping, timing.stall) / 4
        while (try? await Task.sleep(for: step)) != nil {
            let now = ScreenClock.milliseconds
            let (isSilent, lostInputs, isDue) = state.withLock { state -> (Bool, Int?, Bool) in
                let silence = Duration.milliseconds(now - state.lastHeard)
                var lostInputs: Int?
                if !state.isStalled, wait(state, now: now) > timing.stall {
                    state.isStalled = true
                    lostInputs = state.inputs.drop()
                }
                let isDue = state.pinged == nil && silence > timing.ping
                if isDue { state.pinged = now }
                return (silence > timing.silence, lostInputs, isDue)
            }
            if isSilent { return fail(.silent) }
            if let lostInputs { event.yield(.stalled(lostInputs: lostInputs)) }
            guard isDue else { continue }
            Task { [weak self, channel] in
                guard await channel.ping(), let self else { return }
                state.withLock { $0.pinged = nil }
                heard()
            }
        }
    }

    private func fail(_ code: ScreenClose) {
        guard end(code, tells: true) else { return }
        channel.close(code)
    }

    @discardableResult
    private func end(_ code: ScreenClose?, tells: Bool) -> Bool {
        let (isFirst, lost) = state.withLock { state in
            defer { state.didEnd = true }
            return (!state.didEnd, state.inputs.unanswered)
        }
        guard isFirst else { return false }
        if tells { event.yield(.ended(code, lostInputs: lost)) }
        event.finish()
        return true
    }
}
