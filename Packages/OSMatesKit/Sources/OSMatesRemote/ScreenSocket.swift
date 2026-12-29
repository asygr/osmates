import Darwin
import Foundation
import NIOCore
import NIOWebSocket
import OSMatesApplication
import OSMatesDomain
import OSMatesScreenWire
import Synchronization

// A screen's WebSocket and the worker's socket behind it. The worker reads and makes every message; here are the times
// they came at, the pings, the limits on what the worker hasn't read, and the end (docs/remote-protocol.md section 5).
final class ScreenSocket: RemoteSocket {
    struct Timing: Sendable {
        var ping = ScreenWire.pingInterval
        var pingWithPictures = ScreenWire.pingIntervalWithPictures
        var silence = ScreenWire.longestSilence
        // For the other end's close.
        var goodbye = Duration.seconds(2)
    }

    // What the kernel and TLS take beside it is most of what a slow link has on the way.
    static let waterMarks = ChannelOptions.Types.WriteBufferWaterMark(low: 64 << 10, high: 256 << 10)

    fileprivate let channel: any Channel
    fileprivate let worker: any ViewChannel
    fileprivate let timing: Timing
    private let state = Mutex((hasEnded: false, isWritable: true, waiting: [CheckedContinuation<Void, Never>]()))
    // Of what the viewer sent, what the worker hasn't read. Then whether a picture went since the last ping.
    fileprivate let unread = Mutex(0)
    fileprivate let sendsPictures = Mutex(false)

    init(channel: any Channel, worker: any ViewChannel, timing: Timing = Timing()) {
        (self.channel, self.worker, self.timing) = (channel, worker, timing)
    }

    // On the channel's loop.
    func start() throws {
        try channel.syncOptions?.setOption(ChannelOptions.writeBufferWaterMark, value: Self.waterMarks)
        try channel.syncOptions?.setOption(ChannelOptions.autoRead, value: false)
        let pipeline = channel.pipeline.syncOperations
        try pipeline.addHandler(WebSocketFrameCheck())
        try pipeline.addHandler(
            NIOWebSocketFrameAggregator(
                minNonFinalFragmentSize: 0, maxAccumulatedFrameCount: 1 << 12,
                maxAccumulatedFrameSize: ScreenWire.largestToHost))
        try pipeline.addHandler(ScreenSocketHandler(self))
        channel.read()
        Task { await self.sendWorkersMessages() }
    }

    // The worker's socket ends before this returns, so no input the viewer sent gets to the machine after it.
    func end(_ close: ScreenClose) { end(code: close.rawValue) }

    func end(code: UInt16) {
        // Before the worker's socket closes, whose end would else give the viewer another code.
        let isFirst = state.withLock { state in
            defer { state.hasEnded = true }
            return !state.hasEnded
        }
        worker.close()
        guard isFirst else { return }
        letWritersGo()
        var data = channel.allocator.buffer(capacity: 2)
        data.writeInteger(code)
        channel.writeAndFlush(WebSocketFrame(fin: true, opcode: .connectionClose, data: data), promise: nil)
        let channel = channel
        channel.eventLoop.scheduleTask(in: RemoteHTTPServer.timeAmount(timing.goodbye)) { channel.close(promise: nil) }
    }

    func hasClosed() async { try? await channel.closeFuture.get() }

    fileprivate var hasEnded: Bool { state.withLock { $0.hasEnded } }

    // The worker waits while the viewer's path is full, and its pictures with it.
    private func sendWorkersMessages() async {
        for await data in worker.messages {
            guard let link = try? ScreenLink.decode(data) else { break }
            switch link {
            case .send(let message):
                await waitUntilWritable()
                guard !hasEnded else { return }
                if message.first == Self.frameType { sendsPictures.withLock { $0 = true } }
                channel.writeAndFlush(
                    WebSocketFrame(fin: true, opcode: .binary, data: channel.allocator.buffer(bytes: message)),
                    promise: nil)
            case .read(let count):
                let isEmpty = unread.withLock { unread in
                    unread -= Int(count)
                    return unread <= 0
                }
                if isEmpty { channel.pipeline.fireUserInboundEventTriggered(ScreenSocketHandler.WorkerHasRead()) }
            case .end(let code): return end(code: code)
            case .opened, .received, .roundTrip: return end(.goingAway)
            }
        }
        // The worker went without a word, and the machine with it.
        end(.machineStopped)
    }

    private static let frameType: UInt8 = 0x03

    private func waitUntilWritable() async {
        await withCheckedContinuation { continuation in
            let isReady = state.withLock { state in
                guard !state.isWritable, !state.hasEnded else { return true }
                state.waiting.append(continuation)
                return false
            }
            if isReady { continuation.resume() }
        }
    }

    fileprivate func writabilityChanged(_ isWritable: Bool) {
        state.withLock { $0.isWritable = isWritable }
        if isWritable { letWritersGo() }
    }

    private func letWritersGo() {
        let waiting = state.withLock { state in
            defer { state.waiting = [] }
            return state.waiting
        }
        for continuation in waiting { continuation.resume() }
    }

    fileprivate func closed() {
        state.withLock { $0.hasEnded = true }
        worker.close()
        letWritersGo()
    }
}

// With autoRead off it asks for more only while the worker keeps up.
final class ScreenSocketHandler: ChannelInboundHandler {
    typealias InboundIn = WebSocketFrame
    typealias OutboundOut = WebSocketFrame

    struct WorkerHasRead: Sendable {}

    // A worker that hangs with this much behind it is as good as gone.
    private static let largestBacklog = 2 << 20
    private static let clipboardType: UInt8 = 0x49

    private let socket: ScreenSocket
    private let writer: BoundedWriter
    private var heardAt = NIODeadline.now()
    private var pingedAt: NIODeadline?
    private var pings: [(number: UInt32, at: UInt64)] = []
    private var lastPing: UInt32 = 0
    // A clipboard's text is far more than may wait unread, so nothing else is read until the worker has it.
    private var waitsForWorker = false
    private var timer: RepeatedTask?

    init(_ socket: ScreenSocket) {
        self.socket = socket
        writer = BoundedWriter(channel: socket.worker, bound: Self.largestBacklog)
    }

    func handlerAdded(context: ChannelHandlerContext) {
        tell(.opened)
        let interval = RemoteHTTPServer.timeAmount(min(socket.timing.pingWithPictures, socket.timing.silence))
        let bound = NIOLoopBound((self, context), eventLoop: context.eventLoop)
        timer = context.eventLoop.scheduleRepeatedTask(initialDelay: .zero, delay: interval) { _ in
            let (handler, context) = bound.value
            handler.check(context)
        }
    }

    func handlerRemoved(context: ChannelHandlerContext) {
        timer?.cancel()
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        guard !socket.hasEnded else {
            if unwrapInboundIn(data).opcode == .connectionClose { context.close(promise: nil) }
            return
        }
        let now = clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW)
        heardAt = .now()
        let frame = unwrapInboundIn(data)
        switch frame.opcode {
        case .binary: received(Data(frame.unmaskedData.readableBytesView), at: now)
        case .text: socket.end(.malformed)
        case .ping:
            guard context.channel.isWritable else { return }
            let pong = WebSocketFrame(fin: true, opcode: .pong, data: frame.unmaskedData)
            context.writeAndFlush(wrapOutboundOut(pong), promise: nil)
        case .pong: answered(frame.unmaskedData, at: now)
        case .connectionClose:
            var data = frame.unmaskedData
            socket.end(code: data.readInteger() ?? ScreenClose.done.rawValue)
            context.close(promise: nil)
        default: break
        }
    }

    func channelReadComplete(context: ChannelHandlerContext) {
        if !waitsForWorker { context.read() }
        context.fireChannelReadComplete()
    }

    func userInboundEventTriggered(context: ChannelHandlerContext, event: Any) {
        guard event is WorkerHasRead else { return context.fireUserInboundEventTriggered(event) }
        guard waitsForWorker, socket.unread.withLock({ $0 <= 0 }) else { return }
        waitsForWorker = false
        context.read()
    }

    func channelWritabilityChanged(context: ChannelHandlerContext) {
        socket.writabilityChanged(context.channel.isWritable)
        context.fireChannelWritabilityChanged()
    }

    func channelInactive(context: ChannelHandlerContext) {
        socket.closed()
        context.fireChannelInactive()
    }

    func errorCaught(context: ChannelHandlerContext, error: any Error) {
        switch error {
        case NIOWebSocketError.invalidFrameLength, NIOWebSocketFrameAggregator.Error.accumulatedFrameSizeIsTooLarge,
            NIOWebSocketFrameAggregator.Error.tooManyFragments:
            socket.end(.malformed)
        case is NIOWebSocketError, is NIOWebSocketFrameAggregator.Error:
            socket.end(code: WebSocketFrameCheck.protocolError)
        // The rest of a stream that broke a rule. A close now, with it unread, would reset the connection and lose the
        // code.
        case ByteToMessageDecoderError.dataReceivedInErrorState where socket.hasEnded: break
        default:
            socket.closed()
            context.close(promise: nil)
        }
    }

    private func received(_ message: Data, at now: UInt64) {
        let unread = socket.unread.withLock { unread in
            unread += message.count
            return unread
        }
        if message.first == Self.clipboardType {
            waitsForWorker = true
        } else if !waitsForWorker, unread > ScreenWire.maximumUnreadBytes {
            return socket.end(.malformed)
        }
        tell(.received(message, at: now))
    }

    // A worker that went gives its reason, or its silence, through the messages it left.
    private func tell(_ link: ScreenLink) {
        if !writer.put(link.encoded), !socket.worker.isClosed { socket.end(.malformed) }
    }

    // Two pings can't be told apart by time alone, so each carries its number.
    private func answered(_ data: ByteBuffer, at now: UInt64) {
        var data = data
        guard let number = data.readInteger(as: UInt32.self),
            let index = pings.firstIndex(where: { $0.number == number })
        else { return }
        let sent = pings[index].at
        pings.removeFirst(index + 1)
        tell(.roundTrip(now > sent ? now - sent : 0))
    }

    private func check(_ context: ChannelHandlerContext) {
        guard !socket.hasEnded else { return }
        guard NIODeadline.now() - heardAt < RemoteHTTPServer.timeAmount(socket.timing.silence) else {
            return socket.end(.silent)
        }
        let isDue = pingedAt.map { NIODeadline.now() - $0 >= RemoteHTTPServer.timeAmount(socket.timing.ping) } ?? true
        let sentPictures = socket.sendsPictures.withLock { sends in
            defer { sends = false }
            return sends
        }
        guard isDue || sentPictures else { return }
        pingedAt = .now()
        lastPing &+= 1
        pings.append((lastPing, clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW)))
        // Those without an answer in the time that ends the socket.
        pings = pings.suffix(64)
        var data = context.channel.allocator.buffer(capacity: 4)
        data.writeInteger(lastPing)
        context.writeAndFlush(wrapOutboundOut(WebSocketFrame(fin: true, opcode: .ping, data: data)), promise: nil)
    }
}
