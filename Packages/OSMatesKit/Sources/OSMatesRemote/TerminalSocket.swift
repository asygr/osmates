import Foundation
import NIOCore
import NIOWebSocket
import OSMatesApplication
import OSMatesScreenWire
import Synchronization

// The way to a machine's SSH port, and its one end.
final class TerminalStream: Sendable {
    fileprivate let stream: any HostStream
    private let closed: @Sendable () -> Void
    private let isOpen = Mutex(true)

    init(_ stream: any HostStream, closed: @escaping @Sendable () -> Void) {
        self.stream = stream
        self.closed = closed
    }

    deinit { close() }

    func close() {
        let isFirst = isOpen.withLock { isOpen in
            defer { isOpen = false }
            return isOpen
        }
        guard isFirst else { return }
        stream.close(reset: false)
        closed()
    }
}

// A terminal's WebSocket with the bytes of an SSH connection in both directions, which this Mac passes on and can't
// read. Each side is read only as fast as the other takes it (docs/remote-protocol.md section 5.2).
final class TerminalSocket: RemoteSocket {
    static let largestPiece = 32 << 10

    fileprivate let channel: any Channel
    fileprivate let behind: TerminalStream
    fileprivate let timing: ScreenSocket.Timing
    fileprivate let typed: AsyncStream<Data>.Continuation
    private let pieces: AsyncStream<Data>
    private let state = Mutex((hasEnded: false, isWritable: true, waiting: [CheckedContinuation<Void, Never>]()))
    // Of what the client sent, what the machine hasn't taken.
    fileprivate let unwritten = Mutex(0)

    init(channel: any Channel, behind: TerminalStream, timing: ScreenSocket.Timing = ScreenSocket.Timing()) {
        (self.channel, self.behind, self.timing) = (channel, behind, timing)
        (pieces, typed) = AsyncStream.makeStream()
    }

    // On the channel's loop.
    func start() throws {
        try channel.syncOptions?.setOption(ChannelOptions.writeBufferWaterMark, value: ScreenSocket.waterMarks)
        try channel.syncOptions?.setOption(ChannelOptions.autoRead, value: false)
        let pipeline = channel.pipeline.syncOperations
        try pipeline.addHandler(WebSocketFrameCheck(readsMasked: true))
        try pipeline.addHandler(
            NIOWebSocketFrameAggregator(
                minNonFinalFragmentSize: 0, maxAccumulatedFrameCount: 1 << 12,
                maxAccumulatedFrameSize: ScreenWire.largestToHost))
        try pipeline.addHandler(TerminalSocketHandler(self))
        channel.read()
        Task { await sendMachinesBytes() }
        Task { await writeClientsBytes() }
    }

    func end(_ close: ScreenClose) { end(code: close.rawValue) }

    fileprivate func end(code: UInt16) {
        let isFirst = state.withLock { state in
            defer { state.hasEnded = true }
            return !state.hasEnded
        }
        behind.close()
        guard isFirst else { return }
        typed.finish()
        letWritersGo()
        var data = channel.allocator.buffer(capacity: 2)
        data.writeInteger(code)
        channel.writeAndFlush(WebSocketFrame(fin: true, opcode: .connectionClose, data: data), promise: nil)
        let channel = channel
        channel.eventLoop.scheduleTask(in: RemoteHTTPServer.timeAmount(timing.goodbye)) { channel.close(promise: nil) }
    }

    func hasClosed() async { try? await channel.closeFuture.get() }

    fileprivate var hasEnded: Bool { state.withLock { $0.hasEnded } }

    private func sendMachinesBytes() async {
        do {
            while let data = try await behind.stream.read(upTo: Self.largestPiece) {
                await waitUntilWritable()
                guard !hasEnded else { return }
                channel.writeAndFlush(
                    WebSocketFrame(fin: true, opcode: .binary, data: channel.allocator.buffer(bytes: data)),
                    promise: nil)
            }
            // sshd closed it, or the machine stopped: the two look the same from here.
            end(.done)
        } catch {
            end(.machineStopped)
        }
    }

    private func writeClientsBytes() async {
        for await data in pieces {
            do {
                try await behind.stream.write(data)
            } catch {
                // What the machine still had to say comes with the end of its reads.
                return await behind.stream.finishWriting()
            }
            let isEmpty = unwritten.withLock { unwritten in
                unwritten -= data.count
                return unwritten <= 0
            }
            if isEmpty { channel.pipeline.fireUserInboundEventTriggered(TerminalSocketHandler.MachineHasRead()) }
        }
    }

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
        behind.close()
        typed.finish()
        letWritersGo()
    }
}

final class TerminalSocketHandler: ChannelInboundHandler {
    typealias InboundIn = WebSocketFrame
    typealias OutboundOut = WebSocketFrame

    struct MachineHasRead: Sendable {}

    // Past it nothing more is read until the machine has taken all of it. A message on top can be as long as one may be.
    static let largestBacklog = 256 << 10

    private let socket: TerminalSocket
    private var heardAt = NIODeadline.now()
    private var pingedAt = NIODeadline.now()
    private var waitsForMachine = false
    private var timer: RepeatedTask?

    init(_ socket: TerminalSocket) {
        self.socket = socket
    }

    func handlerAdded(context: ChannelHandlerContext) {
        let interval = RemoteHTTPServer.timeAmount(min(socket.timing.ping, socket.timing.silence) / 4)
        let bound = NIOLoopBound((self, context), eventLoop: context.eventLoop)
        timer = context.eventLoop.scheduleRepeatedTask(initialDelay: interval, delay: interval) { _ in
            let (handler, context) = bound.value
            handler.check(context)
        }
    }

    func handlerRemoved(context: ChannelHandlerContext) {
        timer?.cancel()
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        let frame = unwrapInboundIn(data)
        guard !socket.hasEnded else {
            if frame.opcode == .connectionClose { context.close(promise: nil) }
            return
        }
        heardAt = .now()
        switch frame.opcode {
        case .binary:
            let bytes = Data(frame.unmaskedData.readableBytesView)
            let unwritten = socket.unwritten.withLock { unwritten in
                unwritten += bytes.count
                return unwritten
            }
            if unwritten > Self.largestBacklog { waitsForMachine = true }
            socket.typed.yield(bytes)
        case .text: socket.end(.malformed)
        case .ping:
            guard context.channel.isWritable else { return }
            let pong = WebSocketFrame(fin: true, opcode: .pong, data: frame.unmaskedData)
            context.writeAndFlush(wrapOutboundOut(pong), promise: nil)
        case .connectionClose:
            var data = frame.unmaskedData
            socket.end(code: data.readInteger() ?? ScreenClose.done.rawValue)
            context.close(promise: nil)
        default: break
        }
    }

    func channelReadComplete(context: ChannelHandlerContext) {
        if !waitsForMachine { context.read() }
        context.fireChannelReadComplete()
    }

    func userInboundEventTriggered(context: ChannelHandlerContext, event: Any) {
        guard event is MachineHasRead else { return context.fireUserInboundEventTriggered(event) }
        guard waitsForMachine, socket.unwritten.withLock({ $0 <= 0 }) else { return }
        waitsForMachine = false
        // Nothing of the client's was read meanwhile, its pongs included.
        heardAt = .now()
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
            socket.end(code: DeviceClose.protocolError.code)
        // As in ScreenSocketHandler: closing now would lose the code.
        case ByteToMessageDecoderError.dataReceivedInErrorState where socket.hasEnded: break
        default:
            socket.closed()
            context.close(promise: nil)
        }
    }

    private func check(_ context: ChannelHandlerContext) {
        guard !socket.hasEnded else { return }
        let now = NIODeadline.now()
        guard waitsForMachine || now - heardAt < RemoteHTTPServer.timeAmount(socket.timing.silence) else {
            return socket.end(.silent)
        }
        guard now - pingedAt >= RemoteHTTPServer.timeAmount(socket.timing.ping) else { return }
        pingedAt = now
        context.writeAndFlush(
            wrapOutboundOut(
                WebSocketFrame(fin: true, opcode: .ping, data: context.channel.allocator.buffer(capacity: 0))),
            promise: nil)
    }
}
